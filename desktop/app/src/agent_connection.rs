//! A process that talks JSON-RPC, one object per line (`codex app-server`, `agy acp`), as the Mac's `AgentConnection`:
//! requests out with their answers awaited, the agent's own requests and notifications handed to the session.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{mpsc, Arc, Mutex};
use std::time::Duration;

use serde_json::Value;

/// Why a request got no result. `code` — the agent's own refusal; none when it didn't answer at all.
#[derive(Debug, Clone, PartialEq)]
pub struct Failure {
    pub message: String,
    pub code: Option<i64>,
}

impl From<Failure> for String {
    fn from(failure: Failure) -> String {
        failure.message
    }
}

pub enum Incoming<E> {
    Answer { id: i64, result: Result<Value, Failure> },
    Event(E),
}

/// One agent's language over the pipes.
pub trait Wire: 'static {
    type Event: Send + 'static;
    /// Before the failures' texts: «codex: no answer».
    const NAME: &'static str;
    fn incoming(line: &str) -> Incoming<Self::Event>;
    /// The refusal of a request that came before the session took over: nobody could answer it.
    fn not_ready(event: &Self::Event) -> Option<Vec<u8>>;
}

type Handler<E> = Box<dyn Fn(E) + Send>;
type OnExit = Box<dyn FnOnce() + Send>;

pub struct Connection<W: Wire> {
    child: Mutex<Child>,
    input: Mutex<ChildStdin>,
    pub pid: u32,
    next: AtomicI64,
    pending: Mutex<HashMap<i64, mpsc::Sender<Result<Value, Failure>>>>,
    handler: Mutex<Option<Handler<W::Event>>>,
    on_exit: Mutex<Option<OnExit>>,
}

impl<W: Wire> Connection<W> {
    /// `process` — the program with its arguments and environment; its stderr goes to `errors`.
    pub fn spawn(mut process: Command, folder: &Path, errors: &Path) -> Result<Arc<Self>, String> {
        let errors = std::fs::File::create(errors).map(Stdio::from).unwrap_or_else(|_| Stdio::null());
        process.current_dir(folder).env(claudepult_core::hosted::ENVIRONMENT_KEY, "1").stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(errors);
        let mut child = process.spawn().map_err(|e| format!("{}: {e}", W::NAME))?;
        let (Some(input), Some(output)) = (child.stdin.take(), child.stdout.take()) else {
            let _ = child.kill();
            return Err(format!("{}: no pipes", W::NAME));
        };
        let connection = Arc::new(Self {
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

    /// The session takes over: what the agent says goes to `handler`, its end to `on_exit`.
    pub fn attach(&self, handler: impl Fn(W::Event) + Send + 'static, on_exit: impl FnOnce() + Send + 'static) {
        *self.handler.lock().unwrap() = Some(Box::new(handler));
        *self.on_exit.lock().unwrap() = Some(Box::new(on_exit));
    }

    fn read(&self, output: impl std::io::Read) {
        for line in BufReader::new(output).split(b'\n').map_while(Result::ok) {
            let Ok(text) = String::from_utf8(line) else { continue };
            match W::incoming(text.trim_end_matches('\r')) {
                Incoming::Answer { id, result } => {
                    if let Some(waiting) = self.pending.lock().unwrap().remove(&id) {
                        let _ = waiting.send(result);
                    }
                }
                Incoming::Event(event) => match self.handler.lock().unwrap().as_ref() {
                    Some(handle) => handle(event),
                    None => {
                        if let Some(refusal) = W::not_ready(&event) {
                            self.send(&refusal);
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

    /// Sends a request and waits for its answer, at most `timeout`.
    pub fn call(&self, make: impl FnOnce(i64) -> Vec<u8>, timeout: Duration) -> Result<Value, Failure> {
        self.ask(make, Some(timeout))
    }

    /// Sends a request and waits for its answer; without `timeout` as long as the process lives.
    pub fn ask(&self, make: impl FnOnce(i64) -> Vec<u8>, timeout: Option<Duration>) -> Result<Value, Failure> {
        let failure = |text: &str| Failure { message: format!("{}: {text}", W::NAME), code: None };
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let (sender, receiver) = mpsc::channel();
        self.pending.lock().unwrap().insert(id, sender);
        if !self.send(&make(id)) {
            self.pending.lock().unwrap().remove(&id);
            return Err(failure("not running"));
        }
        let answer = match timeout {
            Some(timeout) => receiver.recv_timeout(timeout),
            None => receiver.recv().map_err(|_| mpsc::RecvTimeoutError::Disconnected),
        };
        match answer {
            Ok(result) => result,
            Err(mpsc::RecvTimeoutError::Timeout) => {
                self.pending.lock().unwrap().remove(&id);
                Err(failure("no answer"))
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => Err(failure("ended")),
        }
    }

    /// Ends the process and what it started (npm's `codex.cmd` starts node, which starts Codex itself).
    pub fn close(&self) {
        claudepult_core::runs::kill(self.pid, true);
        let _ = self.child.lock().unwrap().kill();
    }
}
