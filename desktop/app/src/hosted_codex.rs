//! Codex sessions AI Hub Bar runs itself (`codex app-server`, `claudepult_core::codex_server`), as the Mac's
//! `HostedSessions` Codex part: the process stays, a message starts a turn (one sent while it answers waits in a queue
//! here), «Стоп» interrupts the turn. Its row is written here (`hosted_row`): Codex runs with its hooks off. Approvals
//! and questions become the hook's cards in `approvals/`, answered from the panel, the phone or Telegram.

use std::collections::{HashMap, VecDeque};
use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, Stdio};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use claudepult_core::approvals::{self, Decision, Question};
use claudepult_core::codex_server::{self as server, Event};
use claudepult_core::hooks::APPROVAL_WAIT_SECONDS;
use claudepult_core::hosted_row::{self, Change};
use claudepult_core::journal::{self, Entry, Kind};
use claudepult_core::{command, paths};
use serde_json::{json, Value};

use crate::hosted_list::{HostedList, RESTART_DELAY};

type Handler = Box<dyn Fn(Event) + Send>;
type OnExit = Box<dyn FnOnce() + Send>;

/// One `codex app-server` process: requests out with their answers awaited, Codex's own requests and notifications
/// handed to the session.
pub struct Connection {
    child: Mutex<Child>,
    input: Mutex<ChildStdin>,
    pub pid: u32,
    next: AtomicI64,
    pending: Mutex<HashMap<i64, mpsc::Sender<Result<Value, String>>>>,
    handler: Mutex<Option<Handler>>,
    on_exit: Mutex<Option<OnExit>>,
}

impl Connection {
    fn spawn(program: &Path, folder: &Path, errors: &Path) -> Result<Arc<Connection>, String> {
        let errors = std::fs::File::create(errors).map(Stdio::from).unwrap_or_else(|_| Stdio::null());
        let mut process = command::command(program);
        process
            .args(server::ARGUMENTS)
            .current_dir(folder)
            .env(claudepult_core::hosted::ENVIRONMENT_KEY, "1")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(errors);
        let mut child = process.spawn().map_err(|e| format!("codex: {e}"))?;
        let (Some(input), Some(output)) = (child.stdin.take(), child.stdout.take()) else {
            let _ = child.kill();
            return Err("codex: no pipes".into());
        };
        let connection = Arc::new(Connection {
            pid: child.id(),
            child: Mutex::new(child),
            input: Mutex::new(input),
            next: AtomicI64::new(1),
            pending: Mutex::new(HashMap::new()),
            handler: Mutex::new(None),
            on_exit: Mutex::new(None),
        });
        let reader = connection.clone();
        std::thread::spawn(move || reader.read(output));
        Ok(connection)
    }

    fn read(&self, output: impl std::io::Read) {
        for line in BufReader::new(output).split(b'\n').map_while(Result::ok) {
            let Ok(text) = String::from_utf8(line) else { continue };
            match server::event(text.trim_end_matches('\r')) {
                Event::Response { id, result } => {
                    if let Some(waiting) = self.pending.lock().unwrap().remove(&id) {
                        let _ = waiting.send(result);
                    }
                }
                event => match self.handler.lock().unwrap().as_ref() {
                    Some(handle) => handle(event),
                    // Before the session took over: nobody could answer it.
                    None => {
                        if let Event::Unsupported { id, .. } | Event::Approval(server::Approval { id, .. }) | Event::Questions(server::Questions { id, .. }) = event {
                            self.send(&server::error(&id, "AI Hub Bar is not ready yet"));
                        }
                    }
                },
            }
        }
        let _ = self.child.lock().unwrap().wait();
        self.pending.lock().unwrap().clear();
        if let Some(exit) = self.on_exit.lock().unwrap().take() {
            exit();
        }
    }

    pub fn send(&self, bytes: &[u8]) -> bool {
        let mut input = self.input.lock().unwrap();
        input.write_all(bytes).and_then(|_| input.flush()).is_ok()
    }

    /// Sends a request and waits for its answer.
    pub fn call(&self, make: impl FnOnce(i64) -> Vec<u8>, timeout: Duration) -> Result<Value, String> {
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let (sender, receiver) = mpsc::channel();
        self.pending.lock().unwrap().insert(id, sender);
        if !self.send(&make(id)) {
            self.pending.lock().unwrap().remove(&id);
            return Err("codex: not running".into());
        }
        match receiver.recv_timeout(timeout) {
            Ok(result) => result,
            Err(mpsc::RecvTimeoutError::Timeout) => {
                self.pending.lock().unwrap().remove(&id);
                Err("codex: no answer".into())
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => Err("codex: ended".into()),
        }
    }

    /// Ends the process and what it started (npm's `codex.cmd` starts node, which starts Codex itself).
    pub fn close(&self) {
        claudepult_core::runs::kill(self.pid, true);
        let _ = self.child.lock().unwrap().kill();
    }
}

enum Ask {
    Approval(Value),
    Questions(Value, Vec<String>),
}

pub struct CodexRun {
    connection: Arc<Connection>,
    folder: PathBuf,
    pub project: String,
    /// An answer is in progress (a turn started and not ended).
    busy: bool,
    /// The answer in progress, once Codex named it.
    turn: Option<String>,
    /// «Стоп» came before Codex named the answer: it is stopped once named.
    stop_asked: bool,
    /// Messages sent while it answered, taken in turn.
    queue: VecDeque<String>,
    /// The approval card's id → what Codex is told when it's answered.
    asked: HashMap<String, Ask>,
    /// A file change's item → its files, for the approval card that follows it.
    files: HashMap<String, Vec<String>>,
    ending: bool,
}

#[derive(Clone)]
pub struct CodexSessions {
    runs: Arc<Mutex<HashMap<String, CodexRun>>>,
    list: HostedList,
}

fn row(id: &str, change: Change) {
    hosted_row::write(&paths::sessions_dir(), id, &change);
}

impl CodexSessions {
    pub fn new(list: HostedList) -> Self {
        Self { runs: Arc::default(), list }
    }

    pub fn count(&self) -> usize {
        self.runs.lock().unwrap().len()
    }

    pub fn contains(&self, id: &str) -> bool {
        self.runs.lock().unwrap().contains_key(id)
    }

    pub fn answering(&self, id: &str) -> Option<bool> {
        self.runs.lock().unwrap().get(id).map(|r| r.busy)
    }

    pub fn project(&self, id: &str) -> Option<String> {
        self.runs.lock().unwrap().get(id).map(|r| r.project.clone())
    }

    /// Starts a Codex session in `folder` with its first message: a new thread, whose id is the session's, or an
    /// existing one (`resume`, a thread id) going on here.
    pub fn start(&self, folder: &Path, project: &str, text: Option<&str>, resume: Option<&str>) -> Result<String, String> {
        let kind = claudepult_core::agents::kind("codex").ok_or("codex")?;
        let program = claudepult_core::agents::detect(kind).ok_or("codex")?;
        let dir = paths::data_dir().join("hosted");
        std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
        let errors = dir.join(format!("codex-{}.stderr.log", claudepult_core::runs::new_id()));
        let connection = Connection::spawn(&program, folder, &errors)?;
        let folder_text = folder.to_string_lossy().into_owned();
        let opened = (|| {
            connection.call(|id| server::initialize(id, env!("CARGO_PKG_VERSION")), Duration::from_secs(60))?;
            connection.send(&server::notification("initialized"));
            let result = connection.call(|id| resume.map_or_else(|| server::thread_start(id, &folder_text), |thread| server::thread_resume(id, thread, &folder_text)), Duration::from_secs(60))?;
            server::thread(&result).ok_or_else(|| "Codex named no thread".to_owned())
        })();
        let (id, transcript) = match opened {
            Ok(thread) if !self.contains(&thread.0) => thread,
            Ok(_) => {
                connection.close();
                return Err("already running here".into());
            }
            Err(error) => {
                connection.close();
                return Err(error);
            }
        };
        let this = self.clone();
        let session = id.clone();
        *connection.handler.lock().unwrap() = Some(Box::new(move |event| this.handle(&session, event)));
        let this = self.clone();
        let session = id.clone();
        *connection.on_exit.lock().unwrap() = Some(Box::new(move || this.ended(&session)));
        let pid = connection.pid;
        self.runs.lock().unwrap().insert(
            id.clone(),
            CodexRun { connection, folder: folder.to_owned(), project: project.to_owned(), busy: false, turn: None, stop_asked: false, queue: VecDeque::new(), asked: HashMap::new(), files: HashMap::new(), ending: false },
        );
        self.list.add(&id, folder, project, true);
        row(&id, Change::Started { folder: folder_text.clone(), project: project.to_owned(), transcript, pid });
        eprintln!("Hosted Codex session {id} started in {folder_text}");
        journal::record(Kind::SessionStarted, Entry::new().key(journal::session_key(&id)).project(project).detail(if resume.is_some() { "AI Hub Bar, Codex, resumed" } else { "AI Hub Bar, Codex" }));
        if let Some(text) = text.filter(|t| !t.is_empty()) {
            self.send(&id, text);
        }
        Ok(id)
    }

    /// A message: a new turn, or (while it answers) the queue. False — not running here.
    pub fn send(&self, id: &str, text: &str) -> bool {
        let mut runs = self.runs.lock().unwrap();
        let Some(run) = runs.get_mut(id) else { return false };
        if run.busy {
            run.queue.push_back(text.to_owned());
            return true;
        }
        drop(runs);
        self.start_turn(id, text)
    }

    fn start_turn(&self, id: &str, text: &str) -> bool {
        let connection = {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id) else { return false };
            run.busy = true;
            run.turn = None;
            run.stop_asked = false;
            run.connection.clone()
        };
        row(id, Change::Prompt(text.to_owned()));
        let this = self.clone();
        let (id, text) = (id.to_owned(), text.to_owned());
        std::thread::spawn(move || match connection.call(|request| server::turn_start(request, &id, &text), Duration::from_secs(120)) {
            Ok(result) => {
                if let Some(turn) = server::turn(&result) {
                    this.named(&id, turn);
                }
            }
            Err(error) => {
                eprintln!("Hosted Codex session {id}: message not taken: {error}");
                this.turn_ended(&id, true);
            }
        });
        true
    }

    /// «Стоп»: stops the answer in progress and what was queued; the session stays.
    pub fn interrupt(&self, id: &str) -> bool {
        let mut runs = self.runs.lock().unwrap();
        let Some(run) = runs.get_mut(id) else { return false };
        run.queue.clear();
        if !run.busy {
            return false;
        }
        match run.turn.clone() {
            None => run.stop_asked = true,
            Some(turn) => {
                drop(runs);
                self.stop(id, &turn);
            }
        }
        true
    }

    fn stop(&self, id: &str, turn: &str) {
        let Some(connection) = self.runs.lock().unwrap().get_mut(id).map(|run| {
            run.stop_asked = false;
            run.connection.clone()
        }) else {
            return;
        };
        let (id, turn) = (id.to_owned(), turn.to_owned());
        std::thread::spawn(move || {
            let _ = connection.call(|request| server::turn_interrupt(request, &id, &turn), Duration::from_secs(30));
        });
    }

    /// Codex named the answer in progress (the `turn/start` result or `turn/started`).
    fn named(&self, id: &str, turn: String) {
        let stop = {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id).filter(|r| r.busy && r.turn.is_none()) else { return };
            run.turn = Some(turn.clone());
            run.stop_asked
        };
        if stop {
            self.stop(id, &turn);
        }
    }

    /// Ends the session's process: its thread stays in Codex's rollout, `codex resume` opens it later.
    pub fn end(&self, id: &str) {
        let Some(connection) = self.runs.lock().unwrap().get_mut(id).map(|run| {
            run.ending = true;
            run.connection.clone()
        }) else {
            return;
        };
        row(id, Change::Ended);
        connection.close();
    }

    pub fn end_all(&self) {
        let ids: Vec<String> = self.runs.lock().unwrap().keys().cloned().collect();
        for id in ids {
            self.end(&id);
        }
    }

    fn handle(&self, id: &str, event: Event) {
        match event {
            Event::Approval(asked) => {
                let files = self.runs.lock().unwrap().get(id).and_then(|r| r.files.get(&asked.item)).map(|paths| server::files_summary(paths)).unwrap_or_default();
                let summary = if asked.tool == server::PATCH_TOOL && !files.is_empty() { files } else { asked.summary };
                self.open(id, &asked.tool, &summary, None, Ask::Approval(asked.id));
            }
            Event::Questions(asked) => match asked.shown {
                Some(shown) => {
                    let summary = shown.first().map(|q| q.question.clone()).unwrap_or_default();
                    self.open(id, server::QUESTION_TOOL, &summary, Some(shown), Ask::Questions(asked.id, asked.ids));
                }
                None => {
                    eprintln!("Hosted Codex session {id}: a question that doesn't fit a card, sent back unanswered");
                    self.send_raw(id, &server::answers(&asked.id, &asked.ids, None));
                }
            },
            Event::Unsupported { id: request, method } => {
                eprintln!("Hosted Codex session {id}: {method} not answered here");
                self.send_raw(id, &server::error(&request, &format!("AI Hub Bar doesn't answer {method}")));
            }
            Event::TurnStarted(turn) => self.named(id, turn),
            Event::TurnEnded { failed, .. } => self.turn_ended(id, failed),
            Event::Action { tool, target } => row(id, Change::Action { tool, target }),
            Event::Files { item, paths } => {
                if let Some(run) = self.runs.lock().unwrap().get_mut(id) {
                    run.files.insert(item, paths);
                }
            }
            Event::Response { .. } | Event::Other => {}
        }
    }

    fn send_raw(&self, id: &str, bytes: &[u8]) {
        let connection = self.runs.lock().unwrap().get(id).map(|r| r.connection.clone());
        if let Some(connection) = connection {
            connection.send(bytes);
        }
    }

    /// An approval or a question as the hook's card; answered, it goes back to Codex.
    fn open(&self, id: &str, tool: &str, summary: &str, questions: Option<Vec<Question>>, ask: Ask) {
        let mut runs = self.runs.lock().unwrap();
        let Some(run) = runs.get_mut(id) else { return };
        match open_request(&paths::approvals_dir(), id, &run.project, tool, summary, questions, run.connection.pid) {
            Ok(approval) => {
                run.asked.insert(approval.clone(), ask);
                drop(runs);
                row(id, Change::Waiting(Some(tool.to_owned())));
                let this = self.clone();
                let session = id.to_owned();
                std::thread::spawn(move || this.watch(&session, &approval));
            }
            Err(error) => {
                eprintln!("Hosted Codex session {id}: request not written: {error}");
                run.connection.send(&reply(&ask, None));
            }
        }
    }

    /// Waits for the card's answer while it is still asked; past the card's time Codex is told no.
    fn watch(&self, id: &str, approval: &str) {
        let dir = paths::approvals_dir();
        let deadline = Instant::now() + Duration::from_secs(APPROVAL_WAIT_SECONDS);
        let asked = || self.runs.lock().unwrap().get(id).is_some_and(|r| r.asked.contains_key(approval));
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
        let mut runs = self.runs.lock().unwrap();
        let Some(run) = runs.get_mut(id) else { return };
        let Some(ask) = run.asked.remove(approval) else { return };
        close_request(&dir, approval);
        run.connection.send(&reply(&ask, decision.as_ref()));
        let clear = run.asked.is_empty() && run.busy;
        drop(runs);
        if clear {
            row(id, Change::Waiting(None));
        }
    }

    fn turn_ended(&self, id: &str, failed: bool) {
        let next = {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id) else { return };
            // Whatever it still asked belonged to the answer that ended.
            for approval in run.asked.keys() {
                close_request(&paths::approvals_dir(), approval);
            }
            run.asked.clear();
            run.files.clear();
            run.busy = false;
            run.turn = None;
            run.stop_asked = false;
            run.queue.pop_front()
        };
        match next {
            Some(text) => {
                self.start_turn(id, &text);
            }
            None => row(id, Change::TurnEnded { failed }),
        }
    }

    fn ended(&self, id: &str) {
        let Some(run) = self.runs.lock().unwrap().remove(id) else { return };
        for approval in run.asked.keys() {
            close_request(&paths::approvals_dir(), approval);
        }
        eprintln!("Hosted Codex session {id} ended{}", if run.ending { " on purpose" } else { "" });
        if !run.ending && !self.list.quitting() && self.list.restart_allowed(id) {
            eprintln!("Hosted Codex session {id}: resumed after it stopped");
            let (this, id, folder, project) = (self.clone(), id.to_owned(), run.folder, run.project);
            std::thread::spawn(move || {
                std::thread::sleep(RESTART_DELAY);
                if this.list.quitting() || this.contains(&id) {
                    return;
                }
                let open = crate::hosted::is_open(&id) == Some(true);
                let resumed = if open { Err("open elsewhere".to_owned()) } else { this.start(&folder, &project, None, Some(&id)) };
                if let Err(error) = resumed {
                    eprintln!("Hosted Codex session {id} not resumed: {error}");
                    if !open {
                        row(&id, Change::Ended);
                    }
                    this.list.remove(&id);
                }
            });
            return;
        }
        row(id, Change::Ended);
        self.list.remove(id);
        journal::record(Kind::SessionEnded, Entry::new().key(journal::session_key(id)).project(run.project).detail("AI Hub Bar, Codex"));
    }
}

/// What Codex is told: a permission allowed or declined; a question's answers, or none when declined.
fn reply(ask: &Ask, decision: Option<&Decision>) -> Vec<u8> {
    match ask {
        Ask::Approval(id) => server::decision(id, decision),
        Ask::Questions(id, ids) => server::answers(id, ids, decision),
    }
}

/// The card as the hook writes it, by Codex (`agent: codex`); its pid is the server's, alive while the session is.
fn open_request(dir: &Path, session: &str, project: &str, tool: &str, summary: &str, questions: Option<Vec<Question>>, pid: u32) -> std::io::Result<String> {
    std::fs::create_dir_all(dir)?;
    let id = claudepult_core::runs::new_id().replace('-', "");
    let created = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs_f64()).unwrap_or(0.0);
    let mut request = json!({
        "id": id, "session_id": session, "project": project, "tool": tool,
        "summary": summary, "created": created, "pid": pid, "agent": "codex",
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
    fn a_codex_card_is_read_back_as_codexs() {
        let dir = std::env::temp_dir().join(format!("hosted-codex-request-{}", std::process::id()));
        let questions = vec![Question { question: "Which?".into(), header: None, multi: false, options: vec![approvals::QuestionOption { label: "A".into(), description: None }, approvals::QuestionOption { label: "B".into(), description: None }] }];
        let id = open_request(&dir, "t-1", "shop", server::QUESTION_TOOL, "Which?", Some(questions), std::process::id()).unwrap();
        let found = approvals::requests(&dir, SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs_f64(), |_| Some(true));
        assert_eq!((found[0].agent.as_deref(), found[0].tool.as_str(), found[0].questions.as_ref().map(Vec::len)), (Some("codex"), server::QUESTION_TOOL, Some(1)));
        assert_eq!(found[0].title(&claudepult_core::i18n::Strings::default()), "Codex спрашивает");
        close_request(&dir, &id);
        let asked = Ask::Questions(json!(3), vec!["q1".into()]);
        let sent: Value = serde_json::from_slice(&reply(&asked, Some(&Decision::Answers(vec!["A".into()])))).unwrap();
        assert_eq!(sent["result"]["answers"]["q1"]["answers"][0], "A");
        let sent: Value = serde_json::from_slice(&reply(&Ask::Approval(json!("x")), Some(&Decision::Allow))).unwrap();
        assert_eq!(sent["result"]["decision"], "accept");
        std::fs::remove_dir_all(&dir).ok();
    }
}
