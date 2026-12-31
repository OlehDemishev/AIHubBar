//! Messages (protocol README «Messages»): the envelope, the bodies the hub receives, the freshness of commands, and the
//! few messages the hub writes at pairing (the Mac's `MobileMessages.swift`).

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value};

use super::encoding::{ascii, hex, is_id, is_lower_hex, parse_json, safe_integer, text_fits, Out};
use super::{sodium, Refusal};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MessageType {
    PairAccept,
    PairReject,
    Hello,
    Sync,
    State,
    Patch,
    Reply,
    ApprovalAnswer,
    TaskStart,
    SessionContinue,
    RunStop,
    RunStopAll,
    RunFetchBranch,
    RunLog,
    /// A session's conversation a page at a time, and working in it (README «Reading and working in a session»).
    SessionLog,
    SessionSend,
    SessionInterrupt,
    SessionStart,
    SessionResume,
    /// Managing a session (README «Managing a session»): the person's title, ending one the hub runs, hiding.
    SessionRename,
    SessionEnd,
    SessionHide,
    /// The files of a session (README «Files of a session»).
    SessionDiff,
    FilesList,
    FilesRead,
    FilesWrite,
    EconomicsGet,
    /// What the hub keeps about one AI service (README «A service's history»).
    LimitsHistory,
    SessionPin,
    SessionRestore,
    SessionDelete,
    SessionsArchived,
    Economics,
    /// «Журнал»: a page of the computer's journal (README «Журнал»).
    JournalGet,
    Journal,
    /// Lumen on the phone (README «The companion»): a question answered in pieces, and its OpenAI voice.
    CompanionAsk,
    CompanionAnswer,
    CompanionSpeech,
    CompanionAudio,
    PushPrefs,
    Unpair,
    /// A controller's own hub's code, offered inside a pairing («Both ways in one step»).
    LinkOffer,
    /// Hub → phone, only sealed inside a push, never on a socket.
    Push,
}

impl MessageType {
    pub const ALL: [MessageType; 43] = [
        MessageType::PairAccept,
        MessageType::PairReject,
        MessageType::Hello,
        MessageType::Sync,
        MessageType::State,
        MessageType::Patch,
        MessageType::Reply,
        MessageType::ApprovalAnswer,
        MessageType::TaskStart,
        MessageType::SessionContinue,
        MessageType::RunStop,
        MessageType::RunStopAll,
        MessageType::RunFetchBranch,
        MessageType::RunLog,
        MessageType::SessionLog,
        MessageType::SessionSend,
        MessageType::SessionInterrupt,
        MessageType::SessionStart,
        MessageType::SessionResume,
        MessageType::SessionRename,
        MessageType::SessionEnd,
        MessageType::SessionHide,
        MessageType::SessionDiff,
        MessageType::FilesList,
        MessageType::FilesRead,
        MessageType::FilesWrite,
        MessageType::EconomicsGet,
        MessageType::LimitsHistory,
        MessageType::SessionPin,
        MessageType::SessionRestore,
        MessageType::SessionDelete,
        MessageType::SessionsArchived,
        MessageType::Economics,
        MessageType::JournalGet,
        MessageType::Journal,
        MessageType::CompanionAsk,
        MessageType::CompanionAnswer,
        MessageType::CompanionSpeech,
        MessageType::CompanionAudio,
        MessageType::PushPrefs,
        MessageType::Unpair,
        MessageType::LinkOffer,
        MessageType::Push,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            MessageType::PairAccept => "pair.accept",
            MessageType::PairReject => "pair.reject",
            MessageType::Hello => "hello",
            MessageType::Sync => "sync",
            MessageType::State => "state",
            MessageType::Patch => "patch",
            MessageType::Reply => "reply",
            MessageType::ApprovalAnswer => "approval.answer",
            MessageType::TaskStart => "task.start",
            MessageType::SessionContinue => "session.continue",
            MessageType::RunStop => "run.stop",
            MessageType::RunStopAll => "run.stop_all",
            MessageType::RunFetchBranch => "run.fetch_branch",
            MessageType::RunLog => "run.log",
            MessageType::SessionLog => "session.log",
            MessageType::SessionSend => "session.send",
            MessageType::SessionInterrupt => "session.interrupt",
            MessageType::SessionStart => "session.start",
            MessageType::SessionResume => "session.resume",
            MessageType::SessionRename => "session.rename",
            MessageType::SessionEnd => "session.end",
            MessageType::SessionHide => "session.hide",
            MessageType::SessionDiff => "session.diff",
            MessageType::FilesList => "files.list",
            MessageType::FilesRead => "files.read",
            MessageType::FilesWrite => "files.write",
            MessageType::EconomicsGet => "economics.get",
            MessageType::LimitsHistory => "limits.history",
            MessageType::SessionPin => "session.pin",
            MessageType::SessionRestore => "session.restore",
            MessageType::SessionDelete => "session.delete",
            MessageType::SessionsArchived => "sessions.archived",
            MessageType::Economics => "economics",
            MessageType::JournalGet => "journal.get",
            MessageType::Journal => "journal",
            MessageType::CompanionAsk => "companion.ask",
            MessageType::CompanionAnswer => "companion.answer",
            MessageType::CompanionSpeech => "companion.speech",
            MessageType::CompanionAudio => "companion.audio",
            MessageType::PushPrefs => "push.prefs",
            MessageType::Unpair => "unpair",
            MessageType::LinkOffer => "link.offer",
            MessageType::Push => "push",
        }
    }

    pub fn parse(text: &str) -> Option<MessageType> {
        MessageType::ALL.into_iter().find(|t| t.as_str() == text)
    }

    /// What changes something on a computer: refused when its `at` is far from now.
    pub fn is_command(self) -> bool {
        matches!(
            self,
            MessageType::ApprovalAnswer
                | MessageType::TaskStart
                | MessageType::SessionContinue
                | MessageType::RunStop
                | MessageType::RunStopAll
                | MessageType::RunFetchBranch
                | MessageType::PushPrefs
                | MessageType::Unpair
                | MessageType::LinkOffer
                | MessageType::SessionSend
                | MessageType::SessionInterrupt
                | MessageType::SessionStart
                | MessageType::SessionResume
                | MessageType::SessionRename
                | MessageType::SessionEnd
                | MessageType::SessionHide
                | MessageType::SessionPin
                | MessageType::SessionRestore
                | MessageType::SessionDelete
                | MessageType::FilesWrite
        )
    }

    /// What the phone sends the hub (README «Messages», the table).
    pub fn phone_sends(self) -> bool {
        !matches!(
            self,
            MessageType::PairAccept
                | MessageType::PairReject
                | MessageType::State
                | MessageType::Patch
                | MessageType::Reply
                | MessageType::Economics
                | MessageType::Journal
                | MessageType::CompanionAnswer
                | MessageType::CompanionAudio
                | MessageType::Push
        )
    }
}

pub const COMMAND_MAX_AGE: i64 = 300;
pub const COMMAND_MAX_AHEAD: i64 = 60;

#[derive(Debug, Clone, PartialEq)]
pub struct Message {
    pub t: MessageType,
    pub id: String,
    pub re: Option<String>,
    pub at: i64,
    pub b: Map<String, Value>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Envelope {
    Known(Message),
    /// A `t` this side does not know: answered `reply {ok: false, error: {code: "unknown"}}` (`unknown_reply`).
    Unknown { t: String, id: String },
}

/// The envelope of an opened frame (`shape`, `version`); the body is `hub_command`'s.
pub fn parse_message(bytes: &[u8]) -> Result<Envelope, Refusal> {
    let value = parse_json(bytes)?;
    let object = value.as_object().ok_or(Refusal::Shape)?;
    let mut keys: Vec<&str> = object.keys().map(String::as_str).collect();
    keys.sort_unstable();
    if keys != ["at", "b", "id", "re", "t", "v"] {
        return Err(Refusal::Shape);
    }
    if object["v"].as_f64() != Some(1.0) {
        return Err(Refusal::Version);
    }
    let id = object["id"].as_str().filter(|id| is_lower_hex(id, 32)).ok_or(Refusal::Shape)?;
    let re = match &object["re"] {
        Value::Null => None,
        Value::String(text) if is_lower_hex(text, 32) => Some(text.clone()),
        _ => return Err(Refusal::Shape),
    };
    let at = safe_integer(&object["at"]).filter(|at| *at >= 0).ok_or(Refusal::Shape)?;
    let b = object["b"].as_object().ok_or(Refusal::Shape)?;
    let t = object["t"].as_str().filter(|t| is_message_type(t)).ok_or(Refusal::Shape)?;
    Ok(match MessageType::parse(t) {
        Some(t) => Envelope::Known(Message { t, id: id.to_owned(), re, at, b: b.clone() }),
        None => Envelope::Unknown { t: t.to_owned(), id: id.to_owned() },
    })
}

/// `[a-z][a-z._]{0,31}`
fn is_message_type(text: &str) -> bool {
    let bytes = text.as_bytes();
    (1..=32).contains(&bytes.len()) && bytes[0].is_ascii_lowercase() && bytes.iter().all(|c| c.is_ascii_lowercase() || *c == b'.' || *c == b'_')
}

/// Refuses (`expired`) a command older than 5 minutes or more than a minute ahead of `now` (seconds).
pub fn check_command_time(message: &Message, now: i64) -> Result<(), Refusal> {
    if message.t.is_command() && (now - message.at > COMMAND_MAX_AGE || message.at - now > COMMAND_MAX_AHEAD) {
        return Err(Refusal::Expired);
    }
    Ok(())
}

// What the hub receives

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Agent {
    Claude,
    Codex,
    Copilot,
    Gemini,
    Cursor,
    Other,
}

impl Agent {
    fn parse(text: &str) -> Option<Agent> {
        Some(match text {
            "claude" => Agent::Claude,
            "codex" => Agent::Codex,
            "copilot" => Agent::Copilot,
            "gemini" => Agent::Gemini,
            "cursor" => Agent::Cursor,
            "other" => Agent::Other,
            _ => return None,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Hello {
    pub device: String,
    pub name: String,
    pub role: String,
    pub platform: String,
    pub app: String,
    pub protocols: Vec<i64>,
    pub computer: Option<String>,
    pub locale: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TaskStart {
    pub computer: String,
    pub project: String,
    pub agent: Agent,
    pub text: String,
    pub when_limit: Option<String>,
    pub worktree: Option<String>,
}

/// Goes on with a session of `sessions` with a new instruction (README «Continuing a session»).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SessionContinue {
    pub session: String,
    pub text: String,
    pub when_limit: Option<String>,
    pub if_open: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct Quiet {
    pub from: i64,
    pub to: i64,
}

/// A message from the phone, its body checked against the schema (unknown body fields are ignored).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HubCommand {
    Hello(Hello),
    Sync { rev: Option<i64> },
    ApprovalAnswer { id: String, allow: bool, answers: Option<Vec<String>> },
    TaskStart(TaskStart),
    SessionContinue(SessionContinue),
    RunStop { id: String },
    RunStopAll,
    RunFetchBranch { id: String },
    RunLog { id: String, after: Option<i64> },
    /// The page older than line `before`, newer than line `after`, or with neither the newest.
    SessionLog { session: String, before: Option<i64>, after: Option<i64> },
    SessionSend { session: String, text: String },
    SessionInterrupt { session: String },
    /// A session the hub runs itself with its first message: `task.start`'s fields, the text up to 16000.
    SessionStart(TaskStart),
    /// A closed session going on as one the hub runs; this hub doesn't yet (it never sends `resumable`).
    SessionResume { session: String, text: String, when_limit: Option<String> },
    /// The person's own title for a session, at most 120 characters; empty takes it away.
    SessionRename { session: String, title: String },
    SessionEnd { session: String },
    SessionHide { session: String },
    SessionPin { session: String, pinned: bool },
    SessionRestore { session: String },
    SessionDelete { session: String },
    SessionsArchived,
    /// The changed files (no path) or one file's diff.
    SessionDiff { session: String, path: Option<String> },
    FilesList { session: String, path: String, after: Option<String> },
    FilesRead { session: String, path: String, offset: i64 },
    /// Byte-range edits against `version` (`None`: a new file).
    FilesWrite { session: String, path: String, version: Option<String>, edits: Vec<(i64, i64, String)> },
    EconomicsGet { size: String },
    LimitsHistory { service: String },
    /// Records older than `before` (the newest when `None`), of `all`, `tasks`, `access` or `other`.
    JournalGet { before: Option<String>, filter: String },
    /// A question for the companion (≤ 2000 characters) with at most 6 earlier exchanges.
    CompanionAsk { text: String, history: Vec<(String, String)>, detailed: bool, voice: bool },
    /// One piece of an answer for the Mac's OpenAI voice (≤ 600 characters).
    CompanionSpeech { text: String },
    PushPrefs { events: Vec<(String, bool)>, quiet: Option<Quiet> },
    Unpair,
    /// `aihubbar://pair?…`, at most 2048 characters.
    LinkOffer { code: String },
    /// Only the hub sends these; a phone that sends one is ignored.
    NotForHub(MessageType),
}

struct Body<'a>(&'a Map<String, Value>);

impl Body<'_> {
    fn value(&self, key: &str) -> Option<&Value> {
        self.0.get(key)
    }

    fn string(&self, key: &str) -> Option<&str> {
        self.0.get(key).and_then(Value::as_str)
    }

    fn required(&self, key: &str, valid: impl Fn(&str) -> bool) -> Result<String, Refusal> {
        self.string(key).filter(|text| valid(text)).map(str::to_owned).ok_or(Refusal::Shape)
    }

    /// Absent is fine; present must be a string that is valid (null is not).
    fn optional(&self, key: &str, valid: impl Fn(&str) -> bool) -> Result<Option<String>, Refusal> {
        match self.0.get(key) {
            None => Ok(None),
            Some(value) => value.as_str().filter(|text| valid(text)).map(|t| Some(t.to_owned())).ok_or(Refusal::Shape),
        }
    }

    /// Absent is fine; present must be a whole number of at least 0.
    fn optional_count(&self, key: &str) -> Result<Option<i64>, Refusal> {
        match self.0.get(key) {
            None => Ok(None),
            Some(value) => safe_integer(value).filter(|n| *n >= 0).map(Some).ok_or(Refusal::Shape),
        }
    }

    fn optional_bool(&self, key: &str) -> Result<Option<bool>, Refusal> {
        match self.0.get(key) {
            None => Ok(None),
            Some(value) => value.as_bool().map(Some).ok_or(Refusal::Shape),
        }
    }
}

/// The most text in one page of a file or a diff (README «Files of a session»).
pub const FILE_PAGE_TEXT: usize = 48000;

/// A path inside a session's folder: relative, `/`-separated, no empty, `.` or `..` segment, no backslash or NUL, at
/// most 1024 code points; `""` is the folder itself.
pub fn is_path(text: &str) -> bool {
    if text.chars().count() > 1024 {
        return false;
    }
    if text.is_empty() {
        return true;
    }
    !text.contains(['\\', '\0']) && text.split('/').all(|part| !part.is_empty() && part != "." && part != "..")
}

fn chars_in(text: &str, range: std::ops::RangeInclusive<usize>) -> bool {
    range.contains(&text.chars().count())
}

/// The body of a message the hub received: `shape` when it does not match its type's schema.
pub fn hub_command(message: &Message) -> Result<HubCommand, Refusal> {
    let b = Body(&message.b);
    Ok(match message.t {
        MessageType::Hello => {
            let role = b.string("role").filter(|r| ["hub", "phone"].contains(r)).ok_or(Refusal::Shape)?;
            let platform = b
                .string("platform")
                .filter(|p| ["macos", "ios", "android", "windows", "linux"].contains(p))
                .ok_or(Refusal::Shape)?;
            let protocols = b.value("protocols").and_then(Value::as_array).filter(|p| (1..=8).contains(&p.len())).ok_or(Refusal::Shape)?;
            let versions = protocols
                .iter()
                .map(|item| safe_integer(item).filter(|v| *v >= 1).ok_or(Refusal::Shape))
                .collect::<Result<Vec<i64>, Refusal>>()?;
            b.optional_bool("pro")?;
            b.optional_bool("main_capable")?;
            HubCommand::Hello(Hello {
                device: b.required("device", |d| is_lower_hex(d, 16))?,
                name: b.required("name", text_fits)?,
                role: role.to_owned(),
                platform: platform.to_owned(),
                app: b.required("app", |a| chars_in(a, 1..=32))?,
                protocols: versions,
                computer: b.optional("computer", is_id)?,
                locale: b.optional("locale", |l| l.chars().count() <= 35)?,
            })
        }
        MessageType::Sync => match b.value("rev") {
            Some(Value::Null) => HubCommand::Sync { rev: None },
            Some(rev) if safe_integer(rev).is_some_and(|r| r >= 0) => HubCommand::Sync { rev: safe_integer(rev) },
            _ => return Err(Refusal::Shape),
        },
        MessageType::ApprovalAnswer => {
            let id = b.required("id", |id| ascii(id, 1..=64, |c| c.is_ascii_alphanumeric() || c == b'-'))?;
            let allow = b.value("allow").and_then(Value::as_bool).ok_or(Refusal::Shape)?;
            // A question's answers (README «A question with options»): their shape checked here, their count against
            // the request's questions where it is carried out.
            let answers = match b.value("answers") {
                None => None,
                Some(value) => {
                    let list = value.as_array().filter(|list| (1..=4).contains(&list.len())).ok_or(Refusal::Shape)?;
                    let texts = list
                        .iter()
                        .map(|item| item.as_str().filter(|text| (1..=1000).contains(&text.chars().count())).map(str::to_owned))
                        .collect::<Option<Vec<_>>>()
                        .ok_or(Refusal::Shape)?;
                    Some(texts)
                }
            };
            HubCommand::ApprovalAnswer { id, allow, answers }
        }
        MessageType::TaskStart => {
            let agent = b.string("agent").and_then(Agent::parse).ok_or(Refusal::Shape)?;
            HubCommand::TaskStart(TaskStart {
                computer: b.required("computer", is_id)?,
                project: b.required("project", is_id)?,
                agent,
                text: b.required("text", |t| chars_in(t, 1..=4000))?,
                when_limit: b.optional("when_limit", |w| ["ask", "force", "after_reset"].contains(&w))?,
                worktree: b.optional("worktree", |w| ["auto", "yes"].contains(&w))?,
            })
        }
        MessageType::SessionContinue => HubCommand::SessionContinue(SessionContinue {
            session: b.required("session", is_id)?,
            text: b.required("text", |t| chars_in(t, 1..=4000))?,
            when_limit: b.optional("when_limit", |w| ["ask", "force", "after_reset"].contains(&w))?,
            if_open: b.optional("if_open", |o| ["ask", "fork"].contains(&o))?,
        }),
        MessageType::LinkOffer => HubCommand::LinkOffer { code: b.required("code", |c| c.chars().count() <= 2048 && c.starts_with("aihubbar://pair?"))? },
        MessageType::RunStop => HubCommand::RunStop { id: b.required("id", is_id)? },
        MessageType::RunStopAll => HubCommand::RunStopAll,
        MessageType::RunFetchBranch => HubCommand::RunFetchBranch { id: b.required("id", is_id)? },
        MessageType::RunLog => {
            let id = b.required("id", is_id)?;
            let after = match b.value("after") {
                None => None,
                Some(value) => Some(safe_integer(value).filter(|n| *n >= 0).ok_or(Refusal::Shape)?),
            };
            if let Some(lines) = b.value("lines") {
                let items = lines.as_array().filter(|items| items.len() <= 200).ok_or(Refusal::Shape)?;
                for item in items {
                    let line = item.as_object().ok_or(Refusal::Shape)?;
                    let kind = line.get("kind").and_then(Value::as_str);
                    let text = line.get("text").and_then(Value::as_str);
                    let fine = kind.is_some_and(|k| ["text", "tool", "result", "error"].contains(&k)) && text.is_some_and(|t| t.chars().count() <= 400);
                    if !fine {
                        return Err(Refusal::Shape);
                    }
                }
            }
            b.optional_bool("more")?;
            HubCommand::RunLog { id, after }
        }
        MessageType::SessionLog => {
            let session = b.required("session", is_id)?;
            let before = b.optional_count("before")?;
            let after = b.optional_count("after")?;
            // The hub's answer carries the page: read here only to refuse a malformed one.
            if let Some(lines) = b.value("lines") {
                let items = lines.as_array().filter(|items| items.len() <= 500).ok_or(Refusal::Shape)?;
                for item in items {
                    let line = Body(item.as_object().ok_or(Refusal::Shape)?);
                    let numbered = line.value("n").and_then(safe_integer).is_some_and(|n| n >= 0);
                    let kind = line.string("kind").is_some_and(|k| ["user", "assistant", "tool", "result", "error", "note"].contains(&k));
                    let text = line.string("text").is_some_and(|t| t.chars().count() <= 8000);
                    let at = match line.value("at") {
                        None | Some(Value::Null) => true,
                        Some(value) => safe_integer(value).is_some_and(|t| t >= 0),
                    };
                    let tool = match line.value("tool") {
                        None | Some(Value::Null) => true,
                        Some(Value::String(tool)) => tool.chars().count() <= 64,
                        _ => false,
                    };
                    if !(numbered && kind && text && at && tool) {
                        return Err(Refusal::Shape);
                    }
                    line.optional_bool("cont")?;
                }
            }
            b.optional_bool("more")?;
            b.optional_count("rev")?;
            HubCommand::SessionLog { session, before, after }
        }
        MessageType::SessionSend => HubCommand::SessionSend {
            session: b.required("session", is_id)?,
            text: b.required("text", |t| chars_in(t, 1..=16000))?,
        },
        MessageType::SessionInterrupt => HubCommand::SessionInterrupt { session: b.required("session", is_id)? },
        MessageType::SessionStart => {
            let agent = b.string("agent").and_then(Agent::parse).ok_or(Refusal::Shape)?;
            HubCommand::SessionStart(TaskStart {
                computer: b.required("computer", is_id)?,
                project: b.required("project", is_id)?,
                agent,
                text: b.required("text", |t| chars_in(t, 1..=16000))?,
                when_limit: b.optional("when_limit", |w| ["ask", "force", "after_reset"].contains(&w))?,
                worktree: b.optional("worktree", |w| ["auto", "yes"].contains(&w))?,
            })
        }
        MessageType::SessionResume => HubCommand::SessionResume {
            session: b.required("session", is_id)?,
            text: b.required("text", |t| chars_in(t, 1..=16000))?,
            when_limit: b.optional("when_limit", |w| ["ask", "force"].contains(&w))?,
        },
        MessageType::SessionRename => HubCommand::SessionRename {
            session: b.required("session", is_id)?,
            title: b.required("title", |t| chars_in(t, 0..=120))?,
        },
        MessageType::SessionEnd => HubCommand::SessionEnd { session: b.required("session", is_id)? },
        MessageType::SessionHide => HubCommand::SessionHide { session: b.required("session", is_id)? },
        MessageType::SessionPin => HubCommand::SessionPin {
            session: b.required("session", is_id)?,
            pinned: b.value("pinned").and_then(Value::as_bool).ok_or(Refusal::Shape)?,
        },
        MessageType::SessionRestore => HubCommand::SessionRestore { session: b.required("session", is_id)? },
        MessageType::SessionDelete => HubCommand::SessionDelete { session: b.required("session", is_id)? },
        MessageType::SessionsArchived => HubCommand::SessionsArchived,
        MessageType::SessionDiff => {
            let session = b.required("session", is_id)?;
            let path = b.optional("path", is_path)?;
            // The hub's answer: read here only to refuse a malformed one.
            if let Some(files) = b.value("files") {
                let items = files.as_array().filter(|items| items.len() <= 500).ok_or(Refusal::Shape)?;
                for item in items {
                    let file = Body(item.as_object().ok_or(Refusal::Shape)?);
                    file.required("path", is_path)?;
                    file.required("status", |s| ["added", "modified", "deleted", "renamed"].contains(&s))?;
                    file.optional_count("added")?;
                    file.optional_count("removed")?;
                    file.optional_bool("binary")?;
                }
            }
            b.optional("diff", |d| d.chars().count() <= FILE_PAGE_TEXT)?;
            b.optional_bool("cut")?;
            b.optional_bool("more")?;
            HubCommand::SessionDiff { session, path }
        }
        MessageType::FilesList => {
            let session = b.required("session", is_id)?;
            let path = b.required("path", is_path)?;
            let after = b.optional("after", |a| chars_in(a, 1..=255))?;
            if let Some(entries) = b.value("entries") {
                let items = entries.as_array().filter(|items| items.len() <= 1000).ok_or(Refusal::Shape)?;
                for item in items {
                    let entry = Body(item.as_object().ok_or(Refusal::Shape)?);
                    entry.required("name", |n| chars_in(n, 1..=255))?;
                    entry.required("kind", |k| ["file", "dir", "link"].contains(&k))?;
                    entry.optional_count("size")?;
                    entry.optional_count("modified")?;
                }
            }
            b.optional_bool("more")?;
            HubCommand::FilesList { session, path, after }
        }
        MessageType::FilesRead => {
            let session = b.required("session", is_id)?;
            let path = b.required("path", |p| !p.is_empty() && is_path(p))?;
            let offset = b.optional_count("offset")?.unwrap_or(0);
            b.optional_count("size")?;
            b.optional("version", |v| is_lower_hex(v, 64))?;
            b.optional("text", |t| t.chars().count() <= FILE_PAGE_TEXT)?;
            b.optional_bool("binary")?;
            b.optional_bool("more")?;
            b.optional_bool("editable")?;
            HubCommand::FilesRead { session, path, offset }
        }
        MessageType::FilesWrite => {
            let session = b.required("session", is_id)?;
            let path = b.required("path", |p| !p.is_empty() && is_path(p))?;
            let version = match b.value("version") {
                Some(Value::Null) => None,
                Some(Value::String(v)) if is_lower_hex(v, 64) => Some(v.clone()),
                _ => return Err(Refusal::Shape),
            };
            let mut edits = Vec::new();
            // The answer (the new version) carries no edits.
            if let Some(list) = b.value("edits") {
                let items = list.as_array().filter(|items| (1..=100).contains(&items.len())).ok_or(Refusal::Shape)?;
                for item in items {
                    let edit = item.as_object().ok_or(Refusal::Shape)?;
                    let from = edit.get("from").and_then(Value::as_i64).filter(|n| *n >= 0).ok_or(Refusal::Shape)?;
                    let to = edit.get("to").and_then(Value::as_i64).filter(|n| *n >= 0).ok_or(Refusal::Shape)?;
                    let text = edit.get("text").and_then(Value::as_str).filter(|t| t.chars().count() <= FILE_PAGE_TEXT).ok_or(Refusal::Shape)?;
                    edits.push((from, to, text.to_owned()));
                }
            }
            HubCommand::FilesWrite { session, path, version, edits }
        }
        MessageType::EconomicsGet => HubCommand::EconomicsGet { size: b.required("size", |s| ["question", "task", "feature"].contains(&s))? },
        MessageType::LimitsHistory => HubCommand::LimitsHistory { service: b.required("service", |s| (1..=64).contains(&s.chars().count()))? },
        MessageType::JournalGet => HubCommand::JournalGet {
            before: b.optional("before", is_id)?,
            filter: b.optional("filter", |s| ["all", "tasks", "access", "other"].contains(&s))?.unwrap_or_else(|| "all".to_owned()),
        },
        MessageType::CompanionAsk => {
            let text = b.required("text", |s| (1..=2000).contains(&s.chars().count()))?;
            let mut history = Vec::new();
            if let Some(value) = b.value("history") {
                let items = value.as_array().filter(|items| items.len() <= 6).ok_or(Refusal::Shape)?;
                for item in items {
                    let exchange = item.as_object().ok_or(Refusal::Shape)?;
                    let q = exchange.get("q").and_then(Value::as_str).filter(|q| q.chars().count() <= 1000).ok_or(Refusal::Shape)?;
                    let a = exchange.get("a").and_then(Value::as_str).filter(|a| a.chars().count() <= 3000).ok_or(Refusal::Shape)?;
                    history.push((q.to_owned(), a.to_owned()));
                }
            }
            HubCommand::CompanionAsk {
                text,
                history,
                detailed: b.optional_bool("detailed")?.unwrap_or(false),
                voice: b.optional_bool("voice")?.unwrap_or(false),
            }
        }
        MessageType::CompanionSpeech => HubCommand::CompanionSpeech { text: b.required("text", |s| (1..=600).contains(&s.chars().count()))? },
        MessageType::PushPrefs => {
            let events = b.value("events").and_then(Value::as_object).ok_or(Refusal::Shape)?;
            let mut prefs = Vec::new();
            for (key, value) in events {
                let on = value.as_bool().filter(|_| ["approval", "waiting", "run", "limit", "stuck"].contains(&key.as_str())).ok_or(Refusal::Shape)?;
                prefs.push((key.clone(), on));
            }
            let quiet = match b.value("quiet") {
                None | Some(Value::Null) => None,
                Some(Value::Object(fields)) => {
                    let hour = |key: &str| fields.get(key).and_then(safe_integer).filter(|h| (0..=23).contains(h)).ok_or(Refusal::Shape);
                    Some(Quiet { from: hour("from")?, to: hour("to")? })
                }
                _ => return Err(Refusal::Shape),
            };
            HubCommand::PushPrefs { events: prefs, quiet }
        }
        MessageType::Unpair => HubCommand::Unpair,
        t @ (MessageType::PairAccept
        | MessageType::PairReject
        | MessageType::State
        | MessageType::Patch
        | MessageType::Reply
        | MessageType::Economics
        | MessageType::Journal
        | MessageType::CompanionAnswer
        | MessageType::CompanionAudio
        | MessageType::Push) => HubCommand::NotForHub(t),
    })
}

// What the hub writes at pairing

pub fn new_message_id() -> String {
    hex(&sodium::random(16))
}

/// One message's bytes: the envelope in the protocol's order around `body`.
pub fn message(t: &str, body: Out, id: Option<&str>, re: Option<&str>, at: i64) -> Vec<u8> {
    Out::object(vec![
        ("v", Out::Integer(1)),
        ("t", Out::str(t)),
        ("id", Out::str(id.map(str::to_owned).unwrap_or_else(new_message_id))),
        ("re", re.map(Out::str).unwrap_or(Out::Null)),
        ("at", Out::Integer(at)),
        ("b", body),
    ])
    .bytes()
}

pub struct PairAcceptBody<'a> {
    pub hub: &'a str,
    pub hub_name: &'a str,
    pub computer: &'a str,
    pub relay: &'a str,
    pub request: &'a str,
}

/// The hub's first frame after the press (direction 0, `q` 0), naming the request it answers.
pub fn pair_accept(body: &PairAcceptBody, id: Option<&str>, at: i64) -> Vec<u8> {
    message(
        MessageType::PairAccept.as_str(),
        Out::object(vec![
            ("hub", Out::str(body.hub)),
            ("hub_name", Out::str(body.hub_name)),
            ("computer", Out::str(body.computer)),
            ("protocols", Out::Array(vec![Out::Integer(1)])),
            ("relay", Out::str(body.relay)),
            ("request", Out::str(body.request)),
        ]),
        id,
        None,
        at,
    )
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RejectReason {
    Declined,
    Expired,
    Used,
    Busy,
    Conflict,
}

impl RejectReason {
    pub fn as_str(self) -> &'static str {
        match self {
            RejectReason::Declined => "declined",
            RejectReason::Expired => "expired",
            RejectReason::Used => "used",
            RejectReason::Busy => "busy",
            RejectReason::Conflict => "conflict",
        }
    }
}

pub fn pair_reject(reason: RejectReason, id: Option<&str>, at: i64) -> Vec<u8> {
    message(MessageType::PairReject.as_str(), Out::object(vec![("reason", Out::str(reason.as_str()))]), id, None, at)
}

fn error_reply(code: &str, to: &str, id: Option<&str>, at: i64) -> Vec<u8> {
    message(
        MessageType::Reply.as_str(),
        Out::object(vec![("ok", Out::Bool(false)), ("error", Out::object(vec![("code", Out::str(code))]))]),
        id,
        Some(to),
        at,
    )
}

/// The answer to a message whose `t` this side does not know.
pub fn unknown_reply(to: &str, id: Option<&str>, at: i64) -> Vec<u8> {
    error_reply("unknown", to, id, at)
}

/// `reply {ok: false, error: {code: "expired"}}` for a command refused by `check_command_time`.
pub fn expired_reply(to: &str, id: Option<&str>, at: i64) -> Vec<u8> {
    error_reply("expired", to, id, at)
}
