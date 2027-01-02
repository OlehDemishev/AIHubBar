//! Claude Code sessions AI Hub Bar runs itself («в пульте», docs/specs/SPEC-remote-sessions.md stage 2), as the Mac's
//! `HostedSessions`: the process stays, so the Mac or the phone can type into it (`session.send`), stop the answer in
//! progress (`session.interrupt`) and read it as it comes (`session.log`, from the transcript file the hooks name, as
//! for any session). Its row comes from the hooks as any session's. Permission requests are written as the hook's own
//! (`approvals/`), so «Разрешить» / «Отклонить» work from the panel, the phone and another computer as they do now; a
//! question with options (`AskUserQuestion`) is a card of its own with the options as buttons.
//!
//! Codex sessions (`codex app-server`) are in `hosted_codex`, Antigravity's (`agy acp`) in `hosted_antigravity`; this one
//! answers for all.
//!
//! They survive the app as on the Mac: the list (`hosted_list`) is resumed at the next launch, unless the person chose
//! «Завершить» when quitting; a process that dies by itself is resumed in place, at most three times in ten minutes.
//!
//! Two processes must never write one session (`open_sessions`): one open elsewhere is not resumed here, and one that
//! somebody opens elsewhere while it runs here is let go within seconds.

use std::collections::{HashMap, HashSet};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use claudepult_core::hooks::APPROVAL_WAIT_SECONDS;
use claudepult_core::agy_home::AgyHome;
use claudepult_core::approvals::{self, Question};
use claudepult_core::hosted::{self, Event, Permission};
use claudepult_core::journal::{self, Entry, Kind};
use claudepult_core::i18n::Strings;
use claudepult_core::sessions::Session;
use claudepult_core::{command, open_sessions, paths, process};
use serde_json::{json, Value};

use crate::hosted_antigravity::AGENT as ANTIGRAVITY;
use crate::hosted_list::{HostedList, RESTART_DELAY};

/// How often a session running here is checked for another process that opened it.
const LET_GO_INTERVAL: Duration = Duration::from_secs(3);
/// At launch: how many more times a session still open elsewhere (its old process ending) is tried.
const RESTORE_TRIES: usize = 5;

/// Why a closed session didn't go on here.
#[derive(Debug, PartialEq, Eq)]
pub enum Refusal {
    /// Open somewhere else, or nothing is known of it.
    Open,
    /// Its folder is gone.
    NoFolder,
    Failed(String),
}

impl Refusal {
    pub fn text(&self, texts: &Strings) -> String {
        match self {
            Refusal::Open => texts.t("Сессия сейчас открыта в другом месте: пишите в неё там.").to_owned(),
            Refusal::NoFolder => texts.t("Папки этой сессии уже нет.").to_owned(),
            Refusal::Failed(text) => explained(text, texts),
        }
    }
}

/// A failure's text as it is shown: what the person can do about it in the app's language, anything else as it is.
pub fn explained(text: &str, texts: &Strings) -> String {
    match text {
        crate::hosted_antigravity::SIGNED_OUT => texts.t("Antigravity не выполнил вход: откройте agy в Терминале и войдите.").to_owned(),
        crate::hosted_antigravity::NOT_FOUND => texts.t("Antigravity не найден").to_owned(),
        crate::hosted_antigravity::OPEN => Refusal::Open.text(texts),
        other => other.to_owned(),
    }
}

/// Whether the session is open in some process now; None — nothing is known of it.
pub fn is_open(id: &str) -> Option<bool> {
    // agy keeps no lock another process would meet: who has its files open is asked.
    if open_sessions::record(id, &paths::sessions_dir()).is_some_and(|s| s.agent.as_deref() == Some(ANTIGRAVITY)) {
        return AgyHome::live().is_open(id);
    }
    open_sessions::is_open(id, &paths::sessions_dir(), &paths::claude_dir(), &paths::codex_dir(), chrono::Utc::now(), &open_sessions::is_alive)
}

struct Running {
    child: Child,
    input: ChildStdin,
    folder: PathBuf,
    project: String,
    /// A message went in and its answer hasn't ended yet.
    answering: bool,
    /// Claude's `request_id` → the approval card's id, the tool and its input.
    asked: HashMap<String, (String, String, Value)>,
    interrupts: u32,
    /// Ended on purpose: not reported as a crash.
    ending: bool,
}

#[derive(Clone)]
pub struct Hosted {
    running: Arc<Mutex<HashMap<String, Running>>>,
    codex: crate::hosted_codex::CodexSessions,
    antigravity: crate::hosted_antigravity::AntigravitySessions,
    list: HostedList,
    /// Being resumed now: two devices asking at once start one process.
    resuming: Arc<Mutex<HashSet<String>>>,
}

impl Default for Hosted {
    fn default() -> Self {
        let list = HostedList::default();
        Self { running: Arc::default(), codex: crate::hosted_codex::CodexSessions::new(list.clone()), antigravity: crate::hosted_antigravity::AntigravitySessions::new(list.clone()), list, resuming: Arc::default() }
    }
}

impl Hosted {
    /// How many sessions run here.
    pub fn count(&self) -> usize {
        self.running.lock().unwrap().len() + self.codex.count() + self.antigravity.count()
    }

    /// At launch: the sessions the app left running go on, each resumed in place; one whose folder is gone is dropped,
    /// and so is one somebody went on with meanwhile (asked a few times: its old process may still be ending). Also
    /// starts the watch for sessions opened elsewhere.
    pub fn restore(&self, app: &tauri::AppHandle) {
        let (this, app) = (self.clone(), app.clone());
        std::thread::spawn(move || loop {
            std::thread::sleep(LET_GO_INTERVAL);
            this.let_go_of_opened(&app);
        });
        for kept in self.list.take_kept() {
            let this = self.clone();
            std::thread::spawn(move || {
                let mut tries = 0;
                while is_open(&kept.id) == Some(true) && tries < RESTORE_TRIES {
                    tries += 1;
                    std::thread::sleep(LET_GO_INTERVAL);
                }
                if this.list.quitting() || this.is_hosted(&kept.id) {
                    return;
                }
                let resumed = if is_open(&kept.id) == Some(true) { Err("open elsewhere".to_owned()) } else { this.go_on(kept.agent.as_deref(), Path::new(&kept.folder), &kept.project, None, &kept.id) };
                if let Err(error) = resumed {
                    eprintln!("Hosted session {} not resumed: {error}", kept.id);
                    if !this.is_hosted(&kept.id) {
                        this.list.remove(&kept.id);
                    }
                }
            });
        }
    }

    pub fn is_hosted(&self, id: &str) -> bool {
        self.running.lock().unwrap().contains_key(id) || self.codex.contains(id) || self.antigravity.contains(id)
    }

    /// The project's name of a running session.
    pub fn project(&self, id: &str) -> Option<String> {
        self.running.lock().unwrap().get(id).map(|r| r.project.clone()).or_else(|| self.codex.project(id)).or_else(|| self.antigravity.project(id))
    }

    /// Starts a new Codex session in `folder` with its first message; returns its thread's id once Codex opened it.
    pub fn start_codex(&self, folder: &Path, project: &str, text: Option<&str>) -> Result<String, String> {
        self.codex.start(folder, project, text, None)
    }

    /// Starts a new Antigravity session in `folder` with its first message; returns its conversation's id.
    pub fn start_antigravity(&self, folder: &Path, project: &str, text: Option<&str>) -> Result<String, String> {
        self.antigravity.start(folder, project, text, None)
    }

    /// Whether a paired device may write into a session run here: any, but Antigravity's only while agy asks before it
    /// runs a command or writes a file.
    pub fn takes_message_from_device(&self, id: &str) -> bool {
        self.antigravity.takes_message_from_device(id).unwrap_or(true)
    }

    /// As `send`, for a paired device.
    pub fn send_from_device(&self, id: &str, text: &str) -> bool {
        if self.antigravity.contains(id) { self.antigravity.send(id, text, true) } else { self.send(id, text) }
    }

    /// A session that is no longer open anywhere goes on here, in place, under its own id («Продолжить здесь»), with
    /// its next message when there is one. Asked right before the process starts, not when its row was drawn.
    pub fn resume(&self, session: &Session, text: Option<&str>) -> Result<String, Refusal> {
        let id = session.id.as_str();
        if let Some(here) = self.take_here(id, text) {
            return here;
        }
        if !Path::new(&session.cwd).is_dir() {
            return Err(Refusal::NoFolder);
        }
        if is_open(id) != Some(false) || !self.resuming.lock().unwrap().insert(id.to_owned()) {
            return Err(Refusal::Open);
        }
        // Another device's resume may have ended between the two looks above.
        let started = self.take_here(id, text).unwrap_or_else(|| {
            self.go_on(session.agent.as_deref(), Path::new(&session.cwd), &session.display_project(), text, id).map_err(Refusal::Failed)
        });
        self.resuming.lock().unwrap().remove(id);
        started
    }

    /// It runs here already: the message goes in as any other.
    fn take_here(&self, id: &str, text: Option<&str>) -> Option<Result<String, Refusal>> {
        self.is_hosted(id).then(|| match text.filter(|t| !t.is_empty()) {
            Some(text) if !self.send(id, text) => Err(Refusal::Failed("not taken".into())),
            _ => Ok(id.to_owned()),
        })
    }

    fn go_on(&self, agent: Option<&str>, folder: &Path, project: &str, text: Option<&str>, id: &str) -> Result<String, String> {
        match agent {
            Some("codex") => self.codex.start(folder, project, text, Some(id)),
            Some(ANTIGRAVITY) => self.antigravity.start(folder, project, text, Some(id)),
            _ => self.launch(folder, project, text, Some(id)),
        }
    }

    /// A Claude Code session running here that another process has opened (a terminal, the Claude app, a background run)
    /// is let go at once, even mid-answer. Codex needs no watch: it keeps others off its thread itself.
    fn let_go_of_opened(&self, app: &tauri::AppHandle) {
        let told = |id: &str, project: &str| crate::sessions::record_other(id, project, crate::strings(app).format("Сессия «%@» открыта в другом месте: AI Hub Bar отпустил её", &[project]));
        for (id, project) in self.antigravity.let_go_of_opened() {
            told(&id, &project);
        }
        let ours: Vec<(String, u32, String)> = self.running.lock().unwrap().iter().filter(|(_, r)| !r.ending).map(|(id, r)| (id.clone(), r.child.id(), r.project.clone())).collect();
        for (id, pid, project) in ours {
            if !open_sessions::is_taken(&id, pid, &paths::sessions_dir(), &paths::claude_dir(), &open_sessions::is_alive, &process::is_descendant) {
                continue;
            }
            if self.running.lock().unwrap().get(&id).is_some_and(|r| r.child.id() == pid && !r.ending) {
                self.end(&id);
                told(&id, &project);
            }
        }
    }

    /// Whether a session running here answers now: None — not running here.
    pub fn answering(&self, id: &str) -> Option<bool> {
        self.running.lock().unwrap().get(id).map(|r| r.answering).or_else(|| self.codex.answering(id)).or_else(|| self.antigravity.answering(id))
    }

    /// Starts a new session in `folder` with its first message; returns its id.
    pub fn start(&self, folder: &Path, project: &str, text: Option<&str>) -> Result<String, String> {
        self.launch(folder, project, text, None)
    }

    fn launch(&self, folder: &Path, project: &str, text: Option<&str>, resume: Option<&str>) -> Result<String, String> {
        let program = claudepult_core::launch::find_claude().ok_or("claude")?;
        let id = resume.map_or_else(claudepult_core::runs::new_id, str::to_owned);
        let dir = log_directory();
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let errors = std::fs::File::create(dir.join(format!("{id}.stderr.log"))).map(Stdio::from).unwrap_or_else(|_| Stdio::null());
        let mut command = command::command(&program);
        command
            .args(hosted::arguments(&id, resume.is_some()))
            .current_dir(folder)
            .env(hosted::ENVIRONMENT_KEY, "1")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(errors);
        // Another account's session is found only with its own folder.
        let other = resume.and_then(|id| open_sessions::record(id, &paths::sessions_dir())).and_then(|s| open_sessions::other_config(&s, &paths::claude_dir()));
        if let Some(config) = other {
            command.env("CLAUDE_CONFIG_DIR", config);
        }
        let mut child = command.spawn().map_err(|e| format!("claude: {e}"))?;
        let (Some(input), Some(output)) = (child.stdin.take(), child.stdout.take()) else {
            let _ = child.kill();
            return Err("claude: no pipes".into());
        };
        self.running.lock().unwrap().insert(
            id.clone(),
            Running { child, input, folder: folder.to_owned(), project: project.to_owned(), answering: false, asked: HashMap::new(), interrupts: 0, ending: false },
        );
        self.list.add(&id, folder, project, None);
        eprintln!("Hosted session {id} started in {}", folder.display());
        journal::record(Kind::SessionStarted, Entry::new().key(journal::session_key(&id)).project(project).detail(if resume.is_some() { "AI Hub Bar, resumed" } else { "AI Hub Bar" }));
        let this = self.clone();
        let reader_id = id.clone();
        std::thread::spawn(move || this.read(&reader_id, output));
        if let Some(text) = text.filter(|t| !t.is_empty()) {
            self.send(&id, text);
        }
        Ok(id)
    }

    /// Types a message into the session; one sent while it answers waits in Claude's queue. False — not running here.
    pub fn send(&self, id: &str, text: &str) -> bool {
        if self.codex.contains(id) {
            return self.codex.send(id, text);
        }
        if self.antigravity.contains(id) {
            return self.antigravity.send(id, text, false);
        }
        let mut running = self.running.lock().unwrap();
        let Some(session) = running.get_mut(id) else { return false };
        if write(&mut session.input, &hosted::user_message(text)) {
            session.answering = true;
            true
        } else {
            false
        }
    }

    /// Stops the answer in progress; the session stays and takes the next message.
    pub fn interrupt(&self, id: &str) -> bool {
        if self.codex.contains(id) {
            return self.codex.interrupt(id);
        }
        if self.antigravity.contains(id) {
            return self.antigravity.interrupt(id);
        }
        let mut running = self.running.lock().unwrap();
        let Some(session) = running.get_mut(id) else { return false };
        session.interrupts += 1;
        let request = format!("aihubbar-interrupt-{}", session.interrupts);
        write(&mut session.input, &hosted::interrupt(&request))
    }

    /// Ends the session's process: its conversation stays in its transcript, `claude --resume` opens it later.
    pub fn end(&self, id: &str) {
        if self.codex.contains(id) {
            return self.codex.end(id);
        }
        if self.antigravity.contains(id) {
            return self.antigravity.end(id);
        }
        let Some(pid) = self.running.lock().unwrap().get_mut(id).map(|session| {
            session.ending = true;
            session.child.id()
        }) else {
            return;
        };
        // With what it started: npm's `claude.cmd` is only a wrapper around the process that writes the session's file.
        claudepult_core::runs::kill(pid, true);
        if let Some(session) = self.running.lock().unwrap().get_mut(id).filter(|s| s.child.id() == pid) {
            let _ = session.child.kill();
        }
    }

    /// The app quits: its sessions end; `keep` leaves them in the list, to be resumed at the next launch.
    pub fn quit(&self, keep: bool) {
        self.list.quit(keep);
        self.end_all();
    }

    fn end_all(&self) {
        let ids: Vec<String> = self.running.lock().unwrap().keys().cloned().collect();
        for id in ids {
            self.end(&id);
        }
        self.codex.end_all();
        self.antigravity.end_all();
    }

    fn read(&self, id: &str, mut output: impl Read) {
        let mut splitter = hosted::LineSplitter::default();
        let mut buffer = [0u8; 16 * 1024];
        loop {
            match output.read(&mut buffer) {
                Ok(0) | Err(_) => break,
                Ok(count) => {
                    for line in splitter.lines(&buffer[..count]) {
                        self.handle(id, hosted::event(&line));
                    }
                }
            }
        }
        self.ended(id);
    }

    fn handle(&self, id: &str, event: Event) {
        let mut running = self.running.lock().unwrap();
        let Some(session) = running.get_mut(id) else { return };
        match event {
            Event::Permission(asked) => {
                let questions = if asked.tool == hosted::QUESTION_TOOL {
                    match hosted::questions(&asked.input) {
                        Some(questions) => Some(questions),
                        None => {
                            // Not a question the card can show: the agent asks in its text.
                            write(&mut session.input, &hosted::permission(&asked.request_id, false, &asked.input, Some(hosted::QUESTION_REFUSAL)));
                            return;
                        }
                    }
                } else {
                    None
                };
                let pid = session.child.id();
                match open_request(&paths::approvals_dir(), id, &session.project, &asked, questions, pid) {
                    Ok(approval) => {
                        session.asked.insert(asked.request_id.clone(), (approval.clone(), asked.tool.clone(), asked.input.clone()));
                        let this = self.clone();
                        let (session_id, request_id) = (id.to_owned(), asked.request_id);
                        std::thread::spawn(move || this.watch(&session_id, &request_id, &approval));
                    }
                    Err(error) => {
                        eprintln!("Hosted session {id}: permission request not written: {error}");
                        write(&mut session.input, &hosted::permission(&asked.request_id, false, &asked.input, None));
                    }
                }
            }
            Event::Cancelled(request_id) => {
                if let Some((approval, _, _)) = session.asked.remove(&request_id) {
                    close_request(&paths::approvals_dir(), &approval);
                }
            }
            Event::TurnEnded => session.answering = false,
            Event::Other => {}
        }
    }

    /// Waits for «Разрешить» / «Отклонить» (or a question's answers) while the request is still asked; past the card's
    /// time the agent is told no, so it doesn't wait for good.
    fn watch(&self, id: &str, request_id: &str, approval: &str) {
        let dir = paths::approvals_dir();
        let deadline = Instant::now() + Duration::from_secs(APPROVAL_WAIT_SECONDS);
        let asked = || self.running.lock().unwrap().get(id).is_some_and(|s| s.asked.contains_key(request_id));
        let mut decision = None;
        while decision.is_none() && Instant::now() < deadline {
            if !asked() {
                return;
            }
            decision = approvals::decision(&dir, approval);
            if decision.is_none() {
                std::thread::sleep(Duration::from_millis(400));
            }
        }
        let mut running = self.running.lock().unwrap();
        let Some(session) = running.get_mut(id) else { return };
        let Some((approval, tool, input)) = session.asked.remove(request_id) else { return };
        close_request(&dir, &approval);
        write(&mut session.input, &hosted::reply(request_id, &tool, &input, decision.as_ref()));
    }

    fn ended(&self, id: &str) {
        let Some(mut session) = self.running.lock().unwrap().remove(id) else { return };
        let status = session.child.wait().ok().and_then(|s| s.code());
        for (approval, _, _) in session.asked.values() {
            close_request(&paths::approvals_dir(), approval);
        }
        eprintln!("Hosted session {id} ended (status {status:?}{})", if session.ending { ", on purpose" } else { "" });
        // A process that died by itself goes on, in place (the spec's «Sessions in AI Hub Bar survive the app»).
        if !session.ending && status != Some(0) && !self.list.quitting() && self.list.restart_allowed(id) {
            eprintln!("Hosted session {id}: resumed after it stopped");
            let (this, id, folder, project) = (self.clone(), id.to_owned(), session.folder, session.project);
            std::thread::spawn(move || {
                std::thread::sleep(RESTART_DELAY);
                if this.list.quitting() || this.is_hosted(&id) {
                    return;
                }
                let resumed = if is_open(&id) == Some(true) { Err("open elsewhere".to_owned()) } else { this.launch(&folder, &project, None, Some(&id)) };
                if let Err(error) = resumed {
                    eprintln!("Hosted session {id} not resumed: {error}");
                    this.list.remove(&id);
                }
            });
            return;
        }
        self.list.remove(id);
        journal::record(Kind::SessionEnded, Entry::new().key(journal::session_key(id)).project(session.project).detail("AI Hub Bar"));
    }
}

/// Where the processes' stderr goes.
fn log_directory() -> PathBuf {
    paths::data_dir().join("hosted")
}

fn write(input: &mut ChildStdin, bytes: &[u8]) -> bool {
    input.write_all(bytes).and_then(|_| input.flush()).is_ok()
}

/// The request as the hook writes it (`hook/src/approvals.rs`), so the app's cards, the phone and «Журнал» take it as
/// any other; its pid is Claude's, alive while the session is. A question's card shows its first question as the
/// summary and carries all of them (`questions`, the Mac's format; the hook never writes it).
fn open_request(dir: &Path, session: &str, project: &str, asked: &Permission, questions: Option<Vec<Question>>, pid: u32) -> std::io::Result<String> {
    std::fs::create_dir_all(dir)?;
    let id = claudepult_core::runs::new_id().replace('-', "");
    let created = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0);
    let summary = questions.as_ref().and_then(|q| q.first()).map_or(asked.summary.as_str(), |q| q.question.as_str());
    let mut request = json!({
        "id": id, "session_id": session, "project": project, "tool": asked.tool,
        "summary": summary, "created": created, "pid": pid, "agent": "claude",
    });
    if let Some(questions) = questions {
        request["questions"] = json!(questions);
    }
    let tmp = dir.join(format!("{id}.tmp"));
    std::fs::write(&tmp, request.to_string())?;
    std::fs::rename(&tmp, dir.join(format!("{id}.request.json")))?;
    Ok(id)
}

fn close_request(dir: &Path, id: &str) {
    let _ = std::fs::remove_file(dir.join(format!("{id}.request.json")));
    let _ = std::fs::remove_file(dir.join(format!("{id}.decision")));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_request_is_written_as_the_hooks_and_read_back_as_one() {
        let dir = std::env::temp_dir().join(format!("hosted-request-{}", std::process::id()));
        let asked = Permission { request_id: "r1".into(), tool: "Bash".into(), summary: "npm test".into(), input: json!({"command": "npm test"}) };
        let id = open_request(&dir, "s-1", "AIHubBar", &asked, None, std::process::id()).unwrap();
        let found = claudepult_core::approvals::requests(&dir, SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64(), |_| Some(true));
        assert_eq!(found.len(), 1);
        assert_eq!((found[0].id.as_str(), found[0].session_id.as_str(), found[0].tool.as_str(), found[0].summary.as_str()), (id.as_str(), "s-1", "Bash", "npm test"));
        assert_eq!(found[0].agent.as_deref(), Some("claude"));
        assert_eq!(found[0].questions, None);
        claudepult_core::approvals::decide(&dir, &id, true).unwrap();
        close_request(&dir, &id);
        assert!(std::fs::read_dir(&dir).unwrap().next().is_none());

        let input = json!({"questions": [{"question": "Which?", "options": [{"label": "A"}, {"label": "B"}]}]});
        let asked = Permission { request_id: "r2".into(), tool: hosted::QUESTION_TOOL.into(), summary: String::new(), input: input.clone() };
        let id = open_request(&dir, "s-1", "AIHubBar", &asked, hosted::questions(&input), std::process::id()).unwrap();
        let found = claudepult_core::approvals::requests(&dir, SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64(), |_| Some(true));
        assert_eq!(found[0].summary, "Which?");
        assert_eq!(found[0].questions.as_ref().map(|q| q[0].options.len()), Some(2));
        close_request(&dir, &id);
        std::fs::remove_dir_all(&dir).ok();
    }
}
