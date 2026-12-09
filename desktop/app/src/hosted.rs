//! Claude Code sessions AI Hub Bar runs itself («в пульте», docs/specs/SPEC-remote-sessions.md stage 2), as the Mac's
//! `HostedSessions`: the process stays, so the Mac or the phone can type into it (`session.send`), stop the answer in
//! progress (`session.interrupt`) and read it as it comes (`session.log`, from the transcript file the hooks name, as
//! for any session). Its row comes from the hooks as any session's. Permission requests are written as the hook's own
//! (`approvals/`), so «Разрешить» / «Отклонить» work from the panel, the phone and another computer as they do now; a
//! question with options (`AskUserQuestion`) is a card of its own with the options as buttons.
//!
//! Codex sessions (`codex app-server`) are in `hosted_codex`; this one answers for both.
//!
//! They survive the app as on the Mac: the list (`hosted_list`) is resumed at the next launch, unless the person chose
//! «Завершить» when quitting; a process that dies by itself is resumed in place, at most three times in ten minutes.

use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Stdio};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use claudepult_core::hooks::APPROVAL_WAIT_SECONDS;
use claudepult_core::approvals::{self, Question};
use claudepult_core::hosted::{self, Event, Permission};
use claudepult_core::journal::{self, Entry, Kind};
use claudepult_core::{command, paths};
use serde_json::{json, Value};

use crate::hosted_list::{HostedList, RESTART_DELAY};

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
    list: HostedList,
}

impl Default for Hosted {
    fn default() -> Self {
        let list = HostedList::default();
        Self { running: Arc::default(), codex: crate::hosted_codex::CodexSessions::new(list.clone()), list }
    }
}

impl Hosted {
    /// How many sessions run here.
    pub fn count(&self) -> usize {
        self.running.lock().unwrap().len() + self.codex.count()
    }

    /// At launch: the sessions the app left running go on, each resumed in place; one whose folder is gone is dropped.
    pub fn restore(&self) {
        for kept in self.list.take_kept() {
            let this = self.clone();
            std::thread::spawn(move || {
                let agent = if kept.is_codex() { "codex" } else { "claude" };
                if let Err(error) = this.resume(agent, Path::new(&kept.folder), &kept.project, &kept.id) {
                    eprintln!("Hosted session {} not resumed: {error}", kept.id);
                    if !this.is_hosted(&kept.id) {
                        this.list.remove(&kept.id);
                    }
                }
            });
        }
    }

    pub fn is_hosted(&self, id: &str) -> bool {
        self.running.lock().unwrap().contains_key(id) || self.codex.contains(id)
    }

    /// The project's name of a running session.
    pub fn project(&self, id: &str) -> Option<String> {
        self.running.lock().unwrap().get(id).map(|r| r.project.clone()).or_else(|| self.codex.project(id))
    }

    /// Starts a new Codex session in `folder` with its first message; returns its thread's id once Codex opened it.
    pub fn start_codex(&self, folder: &Path, project: &str, text: Option<&str>) -> Result<String, String> {
        self.codex.start(folder, project, text, None)
    }

    /// A session that is no longer open anywhere goes on here, in place, under its own id («Продолжить здесь»).
    pub fn resume(&self, agent: &str, folder: &Path, project: &str, id: &str) -> Result<String, String> {
        if self.is_hosted(id) {
            return Err("already running here".into());
        }
        if agent == "codex" {
            self.codex.start(folder, project, None, Some(id))
        } else {
            self.launch(folder, project, None, Some(id))
        }
    }

    /// Whether a session running here answers now: None — not running here.
    pub fn answering(&self, id: &str) -> Option<bool> {
        self.running.lock().unwrap().get(id).map(|r| r.answering).or_else(|| self.codex.answering(id))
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
        let mut child = command.spawn().map_err(|e| format!("claude: {e}"))?;
        let (Some(input), Some(output)) = (child.stdin.take(), child.stdout.take()) else {
            let _ = child.kill();
            return Err("claude: no pipes".into());
        };
        self.running.lock().unwrap().insert(
            id.clone(),
            Running { child, input, folder: folder.to_owned(), project: project.to_owned(), answering: false, asked: HashMap::new(), interrupts: 0, ending: false },
        );
        self.list.add(&id, folder, project, false);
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
        if let Some(session) = self.running.lock().unwrap().get_mut(id) {
            session.ending = true;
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
                if let Err(error) = this.launch(&folder, &project, None, Some(&id)) {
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
