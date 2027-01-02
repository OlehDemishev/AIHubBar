//! Antigravity sessions AI Hub Bar runs itself through `agy acp` (`claudepult_core::agy_acp`), as the Mac's
//! `HostedAntigravity` (docs/specs/SPEC-session-window.md, «Antigravity»). Its row is written here, as Codex's; its
//! conversation is read from agy's own transcript. agy refuses nobody a conversation another process has open, so it is
//! looked at before one goes on, before each message and every few seconds (`AgyHome::is_open`).

use std::collections::{HashMap, VecDeque};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use claudepult_core::agy_acp::{self as acp, Event};
use claudepult_core::agy_home::{Access, AgyHome};
use claudepult_core::approvals::{self, Decision, Question};
use claudepult_core::hooks::APPROVAL_WAIT_SECONDS;
use claudepult_core::hosted_row::{self, Change};
use claudepult_core::journal::{self, Entry, Kind};
use claudepult_core::{command, paths};

use crate::agent_connection::{Failure, Incoming, Wire};
use crate::hosted_codex::{close_request, open_request};
use crate::hosted_list::{HostedList, RESTART_DELAY};

pub const AGENT: &str = "antigravity";
/// Failures the person is told about in the app's language (`hosted::explained`).
pub const SIGNED_OUT: &str = "agy: signed out";
pub const NOT_FOUND: &str = "agy: not found";
pub const OPEN: &str = "agy: open elsewhere";

struct Agy;

impl Wire for Agy {
    type Event = Event;
    const NAME: &'static str = "agy";

    fn incoming(line: &str) -> Incoming<Event> {
        match acp::event(line) {
            Event::Response { id, result } => Incoming::Answer { id, result: result.map_err(|(message, code)| Failure { message, code }) },
            event => Incoming::Event(event),
        }
    }

    fn not_ready(event: &Event) -> Option<Vec<u8>> {
        match event {
            Event::Permission(asked) => Some(acp::cancelled(&asked.id)),
            Event::Form(form) => Some(acp::answers(form, None)),
            Event::Unsupported { id, method } => Some(acp::refusal(id, method)),
            _ => None,
        }
    }
}

type Connection = crate::agent_connection::Connection<Agy>;

enum Ask {
    Permission(acp::Permission),
    Form(acp::Form),
}

impl Ask {
    fn reply(&self, decision: Option<&Decision>) -> Vec<u8> {
        match self {
            Ask::Permission(asked) => acp::decision(asked, decision),
            Ask::Form(form) => acp::answers(form, decision),
        }
    }

    /// What a stopped turn is told: nothing is allowed.
    fn cancelled(&self) -> Vec<u8> {
        match self {
            Ask::Permission(asked) => acp::cancelled(&asked.id),
            Ask::Form(form) => acp::answers(form, None),
        }
    }
}

struct Held {
    text: String,
    from_device: bool,
}

struct Run {
    connection: Arc<Connection>,
    folder: PathBuf,
    project: String,
    /// Requests of `session/prompt` not answered yet. One sent during a turn gets the earlier one answered at once, so
    /// the turn is over only when none is left.
    turns: u32,
    /// «Стоп» presses, to tell a message refused before one from a message it took back.
    stops: u32,
    /// agy takes no message while a card waits: these go after the answer.
    held: VecDeque<Held>,
    /// The approval card's id → what agy is told when it's answered.
    asked: HashMap<String, Ask>,
    ending: bool,
}

/// Where it reads and writes, and how agy is started; the tests put their own.
struct Places {
    sessions: PathBuf,
    approvals: PathBuf,
    logs: PathBuf,
    home: AgyHome,
    agy: Box<dyn Fn() -> Option<Command> + Send + Sync>,
    is_open: Box<dyn Fn(&str) -> Option<bool> + Send + Sync>,
}

impl Places {
    fn live() -> Places {
        let home = AgyHome::live();
        let asked = home.clone();
        Places {
            sessions: paths::sessions_dir(),
            approvals: paths::approvals_dir(),
            logs: paths::data_dir().join("hosted"),
            home,
            agy: Box::new(|| claudepult_core::agents::kind(AGENT).and_then(claudepult_core::agents::detect).map(|path| command::command(&path))),
            is_open: Box::new(move |id| asked.is_open(id)),
        }
    }
}

#[derive(Clone)]
pub struct AntigravitySessions {
    runs: Arc<Mutex<HashMap<String, Run>>>,
    list: HostedList,
    places: Arc<Places>,
}

impl AntigravitySessions {
    pub fn new(list: HostedList) -> Self {
        Self { runs: Arc::default(), list, places: Arc::new(Places::live()) }
    }

    pub fn count(&self) -> usize {
        self.runs.lock().unwrap().len()
    }

    pub fn contains(&self, id: &str) -> bool {
        self.runs.lock().unwrap().contains_key(id)
    }

    pub fn answering(&self, id: &str) -> Option<bool> {
        self.runs.lock().unwrap().get(id).map(|r| r.turns > 0)
    }

    pub fn project(&self, id: &str) -> Option<String> {
        self.runs.lock().unwrap().get(id).map(|r| r.project.clone())
    }

    /// Whether a paired device may write into it: only while agy asks before it runs a command or writes a file. None —
    /// not running here.
    pub fn takes_message_from_device(&self, id: &str) -> Option<bool> {
        let folder = self.runs.lock().unwrap().get(id).map(|r| r.folder.clone())?;
        Some(self.places.home.access(Some(id), &folder) == Access::Limited)
    }

    fn row(&self, id: &str, change: Change) {
        hosted_row::write(&self.places.sessions, id, AGENT, &change);
    }

    fn journal(&self, kind: Kind, id: &str, project: &str, detail: &str) {
        // The tests have no journal of their own.
        if !cfg!(test) {
            journal::record(kind, Entry::new().key(journal::session_key(id)).project(project).detail(detail));
        }
    }

    /// Starts a session in `folder`: a new conversation with its first message, or a closed one (`resume`, its id) going
    /// on here. Returns the conversation's id, which is the session's. Whether another process has it open is looked at
    /// once agy has loaded it, right before anything is written.
    pub fn start(&self, folder: &Path, project: &str, text: Option<&str>, resume: Option<&str>) -> Result<String, String> {
        if resume.is_some_and(|id| self.contains(id)) {
            return Err("already running here".into());
        }
        let mut process = (self.places.agy)().ok_or(NOT_FOUND)?;
        process.args(acp::ARGUMENTS);
        for key in acp::REMOVED_ENVIRONMENT {
            process.env_remove(key);
        }
        std::fs::create_dir_all(&self.places.logs).map_err(|e| e.to_string())?;
        let errors = self.places.logs.join(format!("agy-{}.stderr.log", resume.map_or_else(claudepult_core::runs::new_id, str::to_owned)));
        // Read before agy goes on with it: the model it was last answered by, set back below.
        let model = resume.and_then(|id| self.places.home.last_model(id));
        let connection = Connection::spawn(process, folder, &errors)?;
        let folder_text = folder.to_string_lossy().into_owned();
        let opened = self.open(&connection, &folder_text, resume, model.as_deref());
        let id = match opened {
            Ok(id) => id,
            Err(error) => {
                connection.close();
                return Err(error);
            }
        };
        let transcript = self.places.home.transcript(&id).to_string_lossy().into_owned();
        {
            let mut runs = self.runs.lock().unwrap();
            if runs.contains_key(&id) || self.list.quitting() {
                drop(runs);
                connection.close();
                return Err("already running here".into());
            }
            let run = Run { connection: connection.clone(), folder: folder.to_owned(), project: project.to_owned(), turns: 0, stops: 0, held: VecDeque::new(), asked: HashMap::new(), ending: false };
            runs.insert(id.clone(), run);
        }
        self.list.add(&id, folder, project, Some(AGENT));
        self.row(&id, Change::Started { folder: folder_text.clone(), project: project.to_owned(), transcript: Some(transcript), pid: connection.pid });
        let (this, session) = (self.clone(), id.clone());
        let (that, closed) = (self.clone(), id.clone());
        connection.attach(move |event| this.handle(&session, event), move || that.ended(&closed));
        eprintln!("Hosted Antigravity session {id} started in {folder_text}");
        self.journal(Kind::SessionStarted, &id, project, if resume.is_some() { "AI Hub Bar, Antigravity, resumed" } else { "AI Hub Bar, Antigravity" });
        if let Some(text) = text.filter(|t| !t.is_empty()) {
            // Nobody else has it: it is new, or was looked at just now.
            self.prompt(&id, Held { text: text.to_owned(), from_device: false });
        }
        Ok(id)
    }

    fn open(&self, connection: &Connection, folder: &str, resume: Option<&str>, model: Option<&str>) -> Result<String, String> {
        let wait = Duration::from_secs(60);
        let call = |make: &dyn Fn(i64) -> Vec<u8>| connection.call(make, wait).map_err(|failure| if failure.code == Some(acp::AUTH_REQUIRED) { SIGNED_OUT.to_owned() } else { failure.message });
        call(&|n| acp::initialize(n, env!("CARGO_PKG_VERSION")))?;
        let id = match resume {
            Some(id) => {
                call(&|n| acp::load_session(n, id, folder))?;
                id.to_owned()
            }
            None => acp::session(&call(&|n| acp::new_session(n, folder))?).ok_or("Antigravity named no conversation")?,
        };
        // Ask before commands and edits, whatever the conversation had: a session without that is not run.
        call(&|n| acp::set_mode(n, &id))?;
        if let Some(model) = model {
            if call(&|n| acp::set_model(n, &id, model)).is_err() {
                eprintln!("Hosted Antigravity session {id}: its model is not offered any more, the default stays");
            }
        }
        if resume.is_some() && (self.places.is_open)(&id) != Some(false) {
            return Err(OPEN.into());
        }
        Ok(id)
    }

    /// A message: into the turn or a new one, or held while a card waits. False — not running here, or the conversation
    /// is open elsewhere (then the watch lets it go) or can't be told to be free.
    pub fn send(&self, id: &str, text: &str, from_device: bool) -> bool {
        if !self.contains(id) || (self.places.is_open)(id) != Some(false) {
            return false;
        }
        {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id).filter(|r| !r.ending) else { return false };
            if !run.asked.is_empty() {
                run.held.push_back(Held { text: text.to_owned(), from_device });
                return true;
            }
        }
        self.prompt(id, Held { text: text.to_owned(), from_device });
        true
    }

    fn prompt(&self, id: &str, message: Held) {
        let (connection, stops) = {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id) else { return };
            run.turns += 1;
            (run.connection.clone(), run.stops)
        };
        self.row(id, Change::Prompt(message.text.clone()));
        let (this, id) = (self.clone(), id.to_owned());
        std::thread::spawn(move || {
            let Err(failure) = connection.ask(|request| acp::prompt(request, &id, &message.text), None) else {
                return this.answered(&id, false);
            };
            if failure.code == Some(acp::NOT_TAKEN) {
                // agy asked something just before the message got to it: it goes after the answer.
                let mut runs = this.runs.lock().unwrap();
                if let Some(run) = runs.get_mut(&id).filter(|r| r.stops == stops && !r.asked.is_empty() && r.turns > 1) {
                    run.turns -= 1;
                    run.held.push_front(message);
                    return;
                }
            }
            eprintln!("Hosted Antigravity session {id}: message not taken: {}", failure.message);
            this.answered(&id, true);
        });
    }

    /// One request of a turn is answered; with none left the turn is over.
    fn answered(&self, id: &str, failed: bool) {
        {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id).filter(|r| r.turns > 0) else { return };
            run.turns -= 1;
            if run.turns > 0 {
                return;
            }
            // Whatever it still asked belonged to the turn that ended.
            for approval in run.asked.keys() {
                close_request(&self.places.approvals, approval);
            }
            run.asked.clear();
            if run.ending {
                return;
            }
        }
        self.row(id, Change::TurnEnded { failed });
        self.send_held(id);
    }

    fn send_held(&self, id: &str) {
        loop {
            let message = {
                let mut runs = self.runs.lock().unwrap();
                let Some(run) = runs.get_mut(id).filter(|r| r.asked.is_empty() && !r.ending) else { return };
                let Some(message) = run.held.pop_front() else { return };
                message
            };
            // A setting may have changed while it waited.
            if message.from_device && self.takes_message_from_device(id) != Some(true) {
                eprintln!("Hosted Antigravity session {id}: a device's message is not sent, agy may run without asking now");
                continue;
            }
            if (self.places.is_open)(id) != Some(false) {
                eprintln!("Hosted Antigravity session {id}: a held message is not sent, the conversation may be open elsewhere");
                continue;
            }
            self.prompt(id, message);
        }
    }

    /// «Стоп»: stops the turn, what it asked and what was held; the session stays.
    pub fn interrupt(&self, id: &str) -> bool {
        let mut runs = self.runs.lock().unwrap();
        let Some(run) = runs.get_mut(id) else { return false };
        run.held.clear();
        run.stops += 1;
        for (approval, ask) in run.asked.drain() {
            close_request(&self.places.approvals, &approval);
            run.connection.send(&ask.cancelled());
        }
        run.turns > 0 && run.connection.send(&acp::cancel(id))
    }

    /// Ends the session's process: its conversation stays agy's, `agy --conversation` opens it later.
    pub fn end(&self, id: &str) {
        let Some(connection) = self.runs.lock().unwrap().get_mut(id).map(|run| {
            run.ending = true;
            run.connection.clone()
        }) else {
            return;
        };
        self.row(id, Change::Ended);
        connection.close();
    }

    pub fn end_all(&self) {
        let ids: Vec<String> = self.runs.lock().unwrap().keys().cloned().collect();
        for id in ids {
            self.end(&id);
        }
    }

    /// Those somebody opened elsewhere end here: agy would let both write. Returns them with their projects.
    pub fn let_go_of_opened(&self) -> Vec<(String, String)> {
        let running: Vec<(String, String)> = self.runs.lock().unwrap().iter().filter(|(_, r)| !r.ending).map(|(id, r)| (id.clone(), r.project.clone())).collect();
        let opened: Vec<_> = running.into_iter().filter(|(id, _)| (self.places.is_open)(id) == Some(true)).collect();
        for (id, _) in &opened {
            self.end(id);
        }
        opened
    }

    fn handle(&self, id: &str, event: Event) {
        match event {
            Event::Permission(asked) => {
                let (tool, summary) = (asked.tool.clone(), asked.summary.clone());
                self.ask(id, &tool, &summary, None, Ask::Permission(asked));
            }
            Event::Form(form) => match form.shown.clone() {
                Some(shown) => {
                    let summary = shown.first().map(|q| q.question.clone()).unwrap_or_default();
                    self.ask(id, acp::QUESTION_TOOL, &summary, Some(shown), Ask::Form(form));
                }
                None => {
                    eprintln!("Hosted Antigravity session {id}: a question that doesn't fit a card, sent back unanswered");
                    self.send_raw(id, &acp::answers(&form, None));
                }
            },
            Event::Unsupported { id: request, method } => {
                eprintln!("Hosted Antigravity session {id}: {method} not answered here");
                self.send_raw(id, &acp::refusal(&request, &method));
            }
            Event::Action { tool, target } => {
                if self.runs.lock().unwrap().get(id).is_some_and(|r| r.turns > 0 && r.asked.is_empty() && !r.ending) {
                    self.row(id, Change::Action { tool, target });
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

    /// A permission or a question as the hook's card; answered, it goes back to agy.
    fn ask(&self, id: &str, tool: &str, summary: &str, questions: Option<Vec<Question>>, ask: Ask) {
        let mut runs = self.runs.lock().unwrap();
        let Some(run) = runs.get_mut(id) else { return };
        match open_request(&self.places.approvals, AGENT, id, &run.project, tool, summary, questions, run.connection.pid) {
            Ok(approval) => {
                run.asked.insert(approval.clone(), ask);
                drop(runs);
                self.row(id, Change::Waiting(Some(tool.to_owned())));
                let (this, session) = (self.clone(), id.to_owned());
                std::thread::spawn(move || this.watch(&session, &approval));
            }
            Err(error) => {
                eprintln!("Hosted Antigravity session {id}: request not written: {error}");
                run.connection.send(&ask.reply(None));
            }
        }
    }

    /// Waits for the card's answer while it is still asked; past the card's time agy is told no.
    fn watch(&self, id: &str, approval: &str) {
        let dir = &self.places.approvals;
        let deadline = Instant::now() + Duration::from_secs(APPROVAL_WAIT_SECONDS);
        let asked = || self.runs.lock().unwrap().get(id).is_some_and(|r| r.asked.contains_key(approval));
        let mut decision = None;
        while decision.is_none() && Instant::now() < deadline {
            if !asked() {
                return;
            }
            decision = approvals::decision(dir, approval);
            if decision.is_none() {
                std::thread::sleep(Duration::from_millis(400));
            }
        }
        let working = {
            let mut runs = self.runs.lock().unwrap();
            let Some(run) = runs.get_mut(id) else { return };
            let Some(ask) = run.asked.remove(approval) else { return };
            close_request(dir, approval);
            run.connection.send(&ask.reply(decision.as_ref()));
            if !run.asked.is_empty() {
                return;
            }
            run.turns > 0
        };
        if working {
            self.row(id, Change::Waiting(None));
        }
        self.send_held(id);
    }

    fn ended(&self, id: &str) {
        let Some(run) = self.runs.lock().unwrap().remove(id) else { return };
        for approval in run.asked.keys() {
            close_request(&self.places.approvals, approval);
        }
        eprintln!("Hosted Antigravity session {id} ended{}, {} messages not sent", if run.ending { " on purpose" } else { "" }, run.held.len());
        if !run.ending && !self.list.quitting() && self.list.restart_allowed(id) {
            eprintln!("Hosted Antigravity session {id}: resumed after it stopped");
            let (this, id) = (self.clone(), id.to_owned());
            std::thread::spawn(move || {
                std::thread::sleep(RESTART_DELAY);
                if this.list.quitting() || this.contains(&id) {
                    return;
                }
                if let Err(error) = this.start(&run.folder, &run.project, None, Some(&id)) {
                    eprintln!("Hosted Antigravity session {id} not resumed: {error}");
                    this.row(&id, Change::Ended);
                    this.list.remove(&id);
                }
            });
            return;
        }
        self.row(id, Change::Ended);
        self.list.remove(id);
        self.journal(Kind::SessionEnded, id, &run.project, "AI Hub Bar, Antigravity");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use claudepult_core::approvals::Request;
    use serde_json::{json, Value};
    use std::io::{BufRead, Write};
    use std::sync::atomic::{AtomicU8, Ordering};

    const ID: &str = "0f6f3b1a-8f0e-4f4e-9d55-1d2c6a7b8c9d";
    const FAKE: &str = "AIHUBBAR_FAKE_AGY";

    /// Not a test by itself: this same program, started by the tests below in agy's place. It writes what it got to
    /// `$AIHUBBAR_FAKE_AGY/got.jsonl` and answers as agy 1.6.4 does.
    #[test]
    fn fake_agy() {
        let Some(folder) = std::env::var_os(FAKE).map(PathBuf::from) else { return };
        let mut log = std::fs::OpenOptions::new().create(true).append(true).open(folder.join("got.jsonl")).unwrap();
        // Straight to the pipe: println! would be kept by the test harness.
        let say = |value: Value| {
            let mut out = std::io::stdout().lock();
            out.write_all(format!("{value}\n").as_bytes()).unwrap();
            out.flush().unwrap();
        };
        // The harness has written «test … » with no end of line.
        println!();
        let options = json!([{"optionId": "allow", "kind": "allow_once"}, {"optionId": "always", "kind": "allow_always"}, {"optionId": "deny", "kind": "reject_once"}]);
        let mut waiting: Option<Value> = None;
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            writeln!(log, "{line}").unwrap();
            let got: Value = serde_json::from_str(&line).unwrap();
            let done = |id: &Value| say(json!({"jsonrpc": "2.0", "id": id, "result": {"stopReason": "end_turn"}}));
            match got["method"].as_str() {
                Some("session/new") if folder.join("signed-out").exists() => say(json!({"id": got["id"], "error": {"code": -32000, "message": "Authentication required"}})),
                Some("session/new") => say(json!({"id": got["id"], "result": {"sessionId": ID}})),
                Some("session/prompt") => {
                    let text = got["params"]["prompt"][0]["text"].as_str().unwrap();
                    if let Some(earlier) = waiting.take() {
                        done(&earlier);
                    }
                    match text {
                        "command" => {
                            say(json!({"id": "1", "method": "session/request_permission", "params": {"toolCall": {"name": "run_command", "rawInput": {"CommandLine": "npm test"}}, "options": options}}));
                            waiting = Some(got["id"].clone());
                        }
                        "question" => {
                            say(json!({"id": "2", "method": "elicitation/create", "params": {"requestedSchema": {"properties": {"q1": {"type": "string", "title": "Where?", "oneOf": [{"const": "1", "title": "Memory"}, {"const": "2", "title": "Disk"}]}, "q1_other": {"type": "string"}}}}}));
                            waiting = Some(got["id"].clone());
                        }
                        "hold" | "more" => waiting = Some(got["id"].clone()),
                        _ => done(&got["id"]),
                    }
                }
                Some("session/cancel") => waiting.take().iter().for_each(done),
                Some(_) => say(json!({"id": got["id"], "result": {}})),
                // An answer to what it asked: the turn goes on to its end.
                None => waiting.take().iter().for_each(done),
            }
        }
    }

    struct Bench {
        dir: PathBuf,
        hosted: AntigravitySessions,
        /// Open elsewhere: 0 no, 1 yes, 2 can't be told.
        open: Arc<AtomicU8>,
    }

    impl Bench {
        fn new(name: &str) -> Bench {
            let dir = std::env::temp_dir().join(format!("hosted-agy-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&dir);
            std::fs::create_dir_all(&dir).unwrap();
            let open = Arc::new(AtomicU8::new(0));
            let (folder, asked) = (dir.clone(), open.clone());
            let places = Places {
                sessions: dir.join("sessions"),
                approvals: dir.join("approvals"),
                logs: dir.join("logs"),
                home: AgyHome { folder: dir.join("gemini") },
                agy: Box::new(move || {
                    let mut fake = command::command(&std::env::current_exe().unwrap());
                    // «acp», added at the end, is one more name to run: nothing is called that.
                    fake.args(["hosted_antigravity::tests::fake_agy", "--exact", "--nocapture", "--test-threads=1"]).env(FAKE, &folder);
                    Some(fake)
                }),
                is_open: Box::new(move |_| [Some(false), Some(true), None][asked.load(Ordering::SeqCst) as usize]),
            };
            let hosted = AntigravitySessions { runs: Arc::default(), list: HostedList::at(dir.join("list.json")), places: Arc::new(places) };
            Bench { dir, hosted, open }
        }

        fn start(&self, text: Option<&str>, resume: Option<&str>) -> Result<String, String> {
            self.hosted.start(&self.dir, "shop", text, resume)
        }

        fn got(&self) -> Vec<Value> {
            std::fs::read_to_string(self.dir.join("got.jsonl")).unwrap_or_default().lines().filter_map(|l| serde_json::from_str(l).ok()).collect()
        }

        fn prompts(&self) -> Vec<String> {
            self.got().iter().filter(|g| g["method"] == "session/prompt").map(|g| g["params"]["prompt"][0]["text"].as_str().unwrap().to_owned()).collect()
        }

        fn cards(&self) -> Vec<Request> {
            approvals::requests(&self.dir.join("approvals"), chrono::Utc::now().timestamp_millis() as f64 / 1000.0, |_| Some(true))
        }

        fn row(&self) -> Value {
            serde_json::from_slice(&std::fs::read(self.dir.join("sessions").join(format!("{ID}.json"))).unwrap()).unwrap()
        }

        fn wait(&self, what: &str, until: impl Fn() -> bool) {
            let deadline = Instant::now() + Duration::from_secs(20);
            while !until() {
                assert!(Instant::now() < deadline, "no {what}; got {:?}", self.got());
                std::thread::sleep(Duration::from_millis(30));
            }
        }
    }

    impl Drop for Bench {
        fn drop(&mut self) {
            self.hosted.list.quit(false);
            self.hosted.end_all();
            let deadline = Instant::now() + Duration::from_secs(5);
            while self.hosted.count() > 0 && Instant::now() < deadline {
                std::thread::sleep(Duration::from_millis(30));
            }
            let _ = std::fs::remove_dir_all(&self.dir);
        }
    }

    fn decide(bench: &Bench, card: &Request, decision: Decision) {
        let dir = bench.dir.join("approvals");
        match decision {
            Decision::Answers(given) => approvals::answer(&dir, &card.id, &given),
            other => approvals::decide(&dir, &card.id, matches!(other, Decision::Allow)),
        }
        .unwrap();
    }

    #[test]
    fn a_session_asks_as_cards_and_takes_answers() {
        let bench = Bench::new("cards");
        assert_eq!(bench.start(Some("command"), None).as_deref(), Ok(ID));
        bench.wait("card", || !bench.cards().is_empty());
        // Asking is switched on before the first message.
        let methods: Vec<String> = bench.got().iter().filter_map(|g| g["method"].as_str().map(str::to_owned)).collect();
        assert_eq!(methods, ["initialize", "session/new", "session/set_mode", "session/prompt"]);
        let card = bench.cards().remove(0);
        assert_eq!((card.session_id.as_str(), card.tool.as_str(), card.summary.as_str(), card.agent.as_deref()), (ID, "Bash", "npm test", Some(AGENT)));
        bench.wait("waiting row", || bench.row()["state"] == "waiting");
        assert!(bench.hosted.send(ID, "after the card", false));
        std::thread::sleep(Duration::from_millis(200));
        assert_eq!(bench.prompts(), ["command"], "held while the card waits");
        decide(&bench, &card, Decision::Deny);
        bench.wait("held message", || bench.prompts().len() == 2);
        bench.wait("end", || bench.hosted.answering(ID) == Some(false) && bench.row()["state"] == "done");
        let answer = bench.got().into_iter().find(|g| g["id"] == "1" && g.get("method").is_none()).unwrap();
        assert_eq!(answer["result"]["outcome"]["optionId"], "deny");
        assert!(bench.row()["agent"] == AGENT && bench.row()["transcript_path"].as_str().unwrap().ends_with("transcript_full.jsonl"));

        assert!(bench.hosted.send(ID, "question", false));
        bench.wait("question", || !bench.cards().is_empty());
        let card = bench.cards().remove(0);
        assert_eq!(card.questions.as_ref().unwrap()[0].question, "Where?");
        decide(&bench, &card, Decision::Answers(vec!["Disk".into()]));
        bench.wait("end", || bench.hosted.answering(ID) == Some(false));
        let answer = bench.got().into_iter().find(|g| g["id"] == "2" && g.get("method").is_none()).unwrap();
        assert_eq!(answer["result"]["content"], json!({"q1": "2"}));
    }

    #[test]
    fn the_early_end_of_the_first_prompt_does_not_end_the_turn() {
        let bench = Bench::new("turns");
        bench.start(Some("hold"), None).unwrap();
        bench.wait("first", || bench.prompts().len() == 1);
        assert!(bench.hosted.send(ID, "more", false));
        bench.wait("second", || bench.prompts().len() == 2);
        std::thread::sleep(Duration::from_millis(300));
        assert_eq!(bench.hosted.answering(ID), Some(true));
        assert_eq!(bench.row()["state"], "running");
        assert!(bench.hosted.interrupt(ID));
        bench.wait("stop", || bench.hosted.answering(ID) == Some(false));
    }

    #[test]
    fn one_open_elsewhere_is_refused_and_let_go() {
        let bench = Bench::new("elsewhere");
        // Not told either way is not touched either.
        for state in [1, 2] {
            bench.open.store(state, Ordering::SeqCst);
            assert_eq!(bench.start(Some("x"), Some(ID)), Err(OPEN.to_owned()));
        }
        assert!(bench.hosted.count() == 0 && bench.prompts().is_empty());
        bench.open.store(0, Ordering::SeqCst);
        bench.start(None, Some(ID)).unwrap();
        assert!(bench.got().iter().any(|g| g["method"] == "session/load"));
        assert!(bench.hosted.let_go_of_opened().is_empty());
        bench.open.store(1, Ordering::SeqCst);
        assert!(!bench.hosted.send(ID, "late", false));
        assert_eq!(bench.hosted.let_go_of_opened(), [(ID.to_owned(), "shop".to_owned())]);
        bench.wait("end", || !bench.hosted.contains(ID));
        assert!(bench.prompts().is_empty() && bench.row()["state"] == "ended");
    }

    #[test]
    fn without_a_sign_in_nothing_starts() {
        let bench = Bench::new("signed-out");
        std::fs::write(bench.dir.join("signed-out"), "").unwrap();
        assert_eq!(bench.start(Some("x"), None), Err(SIGNED_OUT.to_owned()));
        assert!(bench.hosted.count() == 0 && !bench.dir.join("sessions").exists());
    }

    #[test]
    fn a_device_writes_only_where_agy_asks() {
        let bench = Bench::new("device");
        bench.start(None, None).unwrap();
        assert_eq!((bench.hosted.takes_message_from_device(ID), bench.hosted.takes_message_from_device("x")), (Some(true), None));
        let settings = bench.hosted.places.home.cli().join("settings.json");
        std::fs::create_dir_all(settings.parent().unwrap()).unwrap();
        std::fs::write(settings, r#"{"toolPermission":"always-proceed"}"#).unwrap();
        assert_eq!(bench.hosted.takes_message_from_device(ID), Some(false));
    }
}
