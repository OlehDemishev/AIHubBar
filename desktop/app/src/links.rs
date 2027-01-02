//! The other computers this one sees from any network (SPEC-computers-relay; the Mac's `MobileLinks`): each has AI Hub
//! Bar of its own, paired once by a code copied there, and is reached in the same network or through the relay. Its
//! sessions stand in the panel and «Пульт» beside those read over SSH, under the machine id `link:<computer>`; here are
//! also its requests' answers, its conversations, a session or a task started there. Shown where the phones are
//! (`phones::is_on`): both wait for the relay to be open to everyone.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use chrono::{DateTime, Utc};
use claudepult_core::approvals::{self, Request};
use claudepult_core::i18n::Strings;
use claudepult_core::journal::{self, Kind, Origin};
use claudepult_core::mobile::encoding::{safe_integer, Out};
use claudepult_core::mobile::identity;
use claudepult_core::mobile::link::{ControllerInfo, LinkRecord, LinkStore, LinkedHub};
use claudepult_core::mobile::link_client::{is_ok, HubState, LinkClient, LinkEvent, LinkFailure, LinkOptions, Route, Timing};
use claudepult_core::mobile::messages::{Message, MessageType};
use claudepult_core::mobile::pairing::Platform;
use claudepult_core::mobile::relay::HttpApi;
use claudepult_core::sessions::{self, Session, State};
use claudepult_core::transcript;
use serde::Serialize;
use serde_json::{json, Value};
use tauri::{AppHandle, Emitter, Manager};
use tauri_plugin_notification::NotificationExt;

use crate::strings;

/// What a linked computer's rows are marked with, in place of an id from Settings.
pub const PREFIX: &str = "link:";

/// What «Связать через интернет» shows.
#[derive(Debug, Clone, Serialize, PartialEq)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum Step {
    Idle,
    Connecting,
    /// The six digits to compare with the other computer's.
    Digits { digits: String },
    Linked { name: String },
    Failed { text: String },
}

struct Inner {
    client: Option<LinkClient>,
    step: Step,
    /// The pairing under way, told to stop when its window closes.
    pairing: Arc<AtomicBool>,
    /// Requests already told of, `<machine>/<id>`.
    notified: HashSet<String>,
    /// Conversations read from there, by link and session.
    logs: HashMap<(String, String), Log>,
}

/// Never held while the client is asked: its events take this lock from the links' threads.
#[derive(Clone)]
pub struct Links {
    inner: Arc<Mutex<Inner>>,
}

impl Default for Links {
    fn default() -> Self {
        Links { inner: Arc::new(Mutex::new(Inner { client: None, step: Step::Idle, pairing: Arc::default(), notified: HashSet::new(), logs: HashMap::new() })) }
    }
}

/// One session of a linked computer, as its hub gave it.
#[derive(Debug, Clone, PartialEq)]
pub struct LinkedSession {
    pub machine: String,
    pub computer: String,
    pub session: Session,
    pub state: State,
    /// How full its context is, from 0 to 1.
    pub context: Option<f64>,
    pub request: Option<Request>,
    /// Its conversation can be read (`log_rev`).
    pub log_rev: Option<i64>,
    /// `session.send` goes in: its AI Hub Bar runs it, or it takes messages where it is open.
    pub writable: bool,
    /// Its AI Hub Bar runs it: «Стоп» works.
    pub hosted: bool,
    /// Closed there, and `session.resume` goes on with it.
    pub resumable: bool,
}

fn text<'a>(item: &'a Value, key: &str) -> Option<&'a str> {
    item.get(key).and_then(Value::as_str).filter(|text| !text.is_empty())
}

fn flag(item: &Value, key: &str) -> bool {
    item.get(key).and_then(Value::as_bool) == Some(true)
}

fn is_own(item: &Value, hub: &LinkedHub) -> bool {
    text(item, "computer").is_some_and(|id| id.eq_ignore_ascii_case(&hub.computer))
}

fn machine_id(hub: &LinkedHub) -> String {
    format!("{PREFIX}{}", hub.computer.to_lowercase())
}

/// The hub's own sessions from its state, as the hook would have written them, so they read like any others. Its
/// workers' are left out: they come over the hub's SSH, and this computer may have them itself.
pub fn linked_sessions(state: &HubState, hub: &LinkedHub) -> Vec<LinkedSession> {
    let requests = state.items("requests").filter(|item| is_own(item, hub)).filter_map(|item| {
        serde_json::from_value::<Request>(json!({
            "id": item.get("id")?, "session_id": item.get("session")?, "project": item.get("project"), "tool": text(item, "tool").unwrap_or("?"),
            "summary": text(item, "summary").unwrap_or_default(), "created": item.get("created_at")?, "agent": item.get("agent"), "questions": item.get("questions"),
        }))
        .ok()
    });
    let mut open = approvals::by_session(requests.collect());
    let mut found: Vec<LinkedSession> = state.items("sessions").filter(|item| is_own(item, hub)).filter_map(|item| linked_session(item, hub)).collect();
    for row in &mut found {
        row.request = open.remove(&row.session.id);
    }
    found
}

fn linked_session(item: &Value, hub: &LinkedHub) -> Option<LinkedSession> {
    let at = |key: &str| item.get(key).and_then(safe_integer).and_then(|at| DateTime::<Utc>::from_timestamp(at, 0)).map(|at| at.to_rfc3339());
    let state = match text(item, "state") {
        Some("stuck") | None => "running",
        Some(state) => state,
    };
    let mut session = Session::from_value(&json!({
        "session_id": text(item, "id").filter(|id| approvals::is_valid_id(id))?, "cwd": "", "state": state, "updated_at": at("updated_at")?,
        "agent": text(item, "agent").unwrap_or("claude"), "project": item.get("project"), "started_at": at("started_at"),
        "first_prompt": item.get("task"), "last_tool": item.get("doing"),
    }))?;
    session.title = text(item, "title").map(|title| title.chars().take(claudepult_core::session_marks::TITLE_LIMIT).collect());
    session.pinned = flag(item, "pinned");
    Some(LinkedSession {
        machine: machine_id(hub),
        computer: hub.name.clone(),
        state: session.state,
        session,
        context: item.get("context_percent").and_then(Value::as_f64).map(|percent| (percent / 100.0).clamp(0.0, 1.0)),
        request: None,
        log_rev: item.get("log_rev").and_then(safe_integer),
        writable: flag(item, "writable") || flag(item, "inbox"),
        hosted: flag(item, "writable"),
        resumable: flag(item, "resumable"),
    })
}

// What the hub answers

/// The answer to `task.start`, `session.start` and `session.resume`.
#[derive(Debug, Clone, Serialize, PartialEq, Default)]
#[serde(rename_all = "camelCase")]
pub struct StartAnswer {
    started: bool,
    /// The hub asks first: `limit` or `busy_folder`, in its own words. The same goes again with the answer.
    question: Option<(String, String)>,
    error: Option<String>,
}

fn error_code(reply: &Message) -> Option<&str> {
    reply.b.get("error")?.get("code")?.as_str()
}

/// `of_session`: «not found» is the session, not a project.
pub fn start_answer(reply: Option<&Message>, of_session: bool, texts: &Strings) -> StartAnswer {
    let failed = |text: String| StartAnswer { error: Some(text), ..StartAnswer::default() };
    let Some(reply) = reply else { return failed(texts.t("Тот компьютер не ответил.").to_owned()) };
    if is_ok(reply) {
        return StartAnswer { started: true, ..StartAnswer::default() };
    }
    if let Some(question) = reply.b.get("question") {
        if let Some(kind) = text(question, "kind") {
            return StartAnswer { question: Some((kind.to_owned(), text(question, "text").unwrap_or_default().to_owned())), ..StartAnswer::default() };
        }
    }
    let said = reply.b.get("error").and_then(|error| text(error, "text"));
    failed(match error_code(reply) {
        Some("not_found") if of_session => texts.t("Этой сессии или её папки там уже нет.").to_owned(),
        Some("not_allowed") if of_session => said.map_or_else(|| texts.t("Эту сессию оттуда продолжить нельзя.").to_owned(), str::to_owned),
        Some("busy") if of_session => texts.t("Сессия там сейчас открыта: пишите в неё как в открытую.").to_owned(),
        Some("unknown") if of_session => texts.t("На том компьютере AI Hub Bar старше: обновите его, чтобы продолжать сессии.").to_owned(),
        Some("not_found") => texts.t("Такого проекта или агента там нет.").to_owned(),
        Some("not_allowed") => said.map_or_else(|| texts.t("Тот компьютер не разрешает фоновые задачи этому агенту.").to_owned(), str::to_owned),
        Some("busy") => texts.t("Тот компьютер сейчас занят: попробуйте чуть позже.").to_owned(),
        Some("rate_limited") => texts.t("Слишком много задач подряд: попробуйте через минуту.").to_owned(),
        _ => said.map_or_else(|| texts.t("Задача не запустилась.").to_owned(), |said| texts.format("Задача не запустилась: %@", &[said])),
    })
}

/// The answer to `session.send` / `session.interrupt`: None when it was taken, else why not.
pub fn into_session_refusal(reply: Option<&Message>, texts: &Strings) -> Option<String> {
    let Some(reply) = reply else { return Some(texts.t("Тот компьютер не ответил.").to_owned()) };
    if is_ok(reply) {
        return None;
    }
    let said = reply.b.get("error").and_then(|error| text(error, "text"));
    Some(match error_code(reply) {
        Some("not_allowed") => said.unwrap_or_else(|| texts.t("В эту сессию оттуда писать нельзя: её ведёт не AI Hub Bar.")).to_owned(),
        Some("not_found") => texts.t("Этой сессии там уже нет.").to_owned(),
        Some("unknown") => texts.t("На том компьютере AI Hub Bar старше: обновите его, чтобы писать в сессии.").to_owned(),
        _ => texts.t("Тот компьютер не принял сообщение.").to_owned(),
    })
}

fn failure_text(failure: &LinkFailure, texts: &Strings) -> String {
    match failure {
        LinkFailure::BadCode => texts.t("Это не код привязки. Скопируйте его на том компьютере: «Привязать компьютер» → «Скопировать код».").to_owned(),
        LinkFailure::Expired => texts.t("Код истёк. Сделайте новый на том компьютере.").to_owned(),
        LinkFailure::Itself => texts.t("Это код этого же компьютера.").to_owned(),
        LinkFailure::Unreachable => texts.t("Тот компьютер не отвечает ни в этой сети, ни через ретранслятор.").to_owned(),
        LinkFailure::OtherRelay => texts.t("Тот компьютер работает через другой ретранслятор.").to_owned(),
        LinkFailure::Refused(_) => texts.t("Тот компьютер отказал в привязке. Сделайте новый код и попробуйте снова.").to_owned(),
        LinkFailure::Timeout => texts.t("Тот компьютер не ответил за 5 минут. Нажмите там «Привязать», когда цифры совпадут.").to_owned(),
        LinkFailure::Cancelled | LinkFailure::Failed => texts.t("Не получилось связать компьютеры.").to_owned(),
    }
}

// A conversation there

/// The lines read of one conversation, by their numbers, and the size of its file they are from.
#[derive(Debug, Clone, Default)]
struct Log {
    lines: BTreeMap<usize, transcript::Line>,
    rev: i64,
}

/// A page of `session.log`.
#[derive(Debug, PartialEq)]
pub struct LogPage {
    pub lines: Vec<transcript::Line>,
    pub more: bool,
    pub rev: i64,
}

pub fn log_page(message: &Message) -> Option<LogPage> {
    let items = message.b.get("lines").filter(|_| message.t == MessageType::SessionLog)?.as_array()?;
    let lines = items
        .iter()
        .filter_map(|item| {
            let number = |key: &str| item.get(key).and_then(safe_integer).and_then(|n| usize::try_from(n).ok());
            let n = number("n")?;
            Some(transcript::Line {
                n,
                kind: transcript::Kind::parse(text(item, "kind")?)?,
                at: item.get("at").and_then(safe_integer).and_then(|at| DateTime::from_timestamp(at, 0)),
                text: item.get("text")?.as_str()?.to_owned(),
                tool: text(item, "tool").map(str::to_owned),
                cont: flag(item, "cont"),
                call: None,
                of: number("of").filter(|of| *of < n),
                hub: text(item, "via") == Some("hub"),
            })
        })
        .collect();
    Some(LogPage { lines, more: message.b.get("more").and_then(Value::as_bool) == Some(true), rev: message.b.get("rev").and_then(safe_integer).unwrap_or(0) })
}

/// The most pages read at once: of a conversation opened for the first time the newest four (two thousand lines, or
/// two hundred kilobytes), the rest stays on that computer.
const PAGES: usize = 4;

/// Brings the kept lines up to what is there now. `page(before, after)` asks the hub.
fn read_log(mut log: Log, page: impl Fn(Option<usize>, Option<usize>) -> Result<LogPage, String>) -> Result<Log, String> {
    let last = log.lines.keys().next_back().copied();
    if let Some(mut last) = last {
        loop {
            let found = page(None, Some(last))?;
            if found.rev < log.rev {
                // The file was written anew: nothing kept counts.
                log = Log::default();
                break;
            }
            let next = found.lines.iter().map(|line| line.n).max();
            log.rev = found.rev;
            log.lines.extend(found.lines.into_iter().map(|line| (line.n, line)));
            match next.filter(|next| found.more && *next > last) {
                Some(next) => last = next,
                None => return Ok(log),
            }
        }
    }
    let mut before = None;
    for _ in 0..PAGES {
        let found = page(before, None)?;
        let first = found.lines.iter().map(|line| line.n).min();
        log.rev = log.rev.max(found.rev);
        log.lines.extend(found.lines.into_iter().map(|line| (line.n, line)));
        match first.filter(|first| found.more && before.is_none_or(|before| *first < before)) {
            Some(first) => before = Some(first),
            None => break,
        }
    }
    Ok(log)
}

// The links

fn changed(app: &AppHandle) {
    let _ = app.emit("links-changed", ());
}

impl Links {
    /// At launch: the computers linked earlier are connected.
    pub fn start(&self, app: &AppHandle) {
        if !crate::phones::is_on(app) || LinkStore::standard().is_empty() {
            return;
        }
        let (this, app) = (self.clone(), app.clone());
        std::thread::spawn(move || {
            if let Err(error) = this.running(&app) {
                eprintln!("Links: not started: {error}");
            }
        });
    }

    pub fn stop(&self) {
        let client = self.inner.lock().unwrap().client.clone();
        if let Some(client) = client {
            client.stop();
        }
    }

    fn client(&self) -> Option<LinkClient> {
        self.inner.lock().unwrap().client.clone()
    }

    fn running(&self, app: &AppHandle) -> Result<LinkClient, String> {
        if let Some(client) = self.client() {
            return Ok(client);
        }
        let known = identity::load().map_err(|failure| format!("{} ({failure:?})", strings(app).t("Не получилось связать компьютеры.")))?;
        let (auth_app, events_app, this) = (app.clone(), app.clone(), self.clone());
        let client = LinkClient::new(LinkOptions {
            store: LinkStore::standard(),
            api: Arc::new(HttpApi::default()),
            // The relay may have given this computer another device id since.
            me: Box::new(move || {
                Some(ControllerInfo {
                    device: identity::load().map_or_else(|_| known.device.clone(), |now| now.device),
                    name: crate::phones::name(),
                    app: env!("CARGO_PKG_VERSION").into(),
                    computer: known.computer.clone(),
                    platform: if cfg!(windows) { Platform::Windows } else { Platform::Linux },
                    model: "PC".into(),
                })
            }),
            auth: Box::new(move || auth_app.state::<crate::phones::Phones>().relay_auth(&auth_app)),
            now: Box::new(|| Utc::now().timestamp()),
            timing: Timing::default(),
            events: Box::new(move |event| this.event(&events_app, event)),
        });
        // Two asking at once: the first made is kept.
        let kept = self.inner.lock().unwrap().client.get_or_insert(client).clone();
        kept.start();
        Ok(kept)
    }

    /// From a link's thread, with nothing locked there.
    fn event(&self, app: &AppHandle, event: LinkEvent) {
        match &event {
            LinkEvent::Linked(record) => {
                journal::record(Kind::ComputerLinked, journal::Entry::new().by(Origin::HERE).computer(Some(&record.hub.name)));
            }
            LinkEvent::Unpaired(pairing) => self.inner.lock().unwrap().logs.retain(|(of, _), _| of != pairing),
            LinkEvent::Changed(_) | LinkEvent::Lost(_) => {}
        }
        self.announce(app);
        let _ = app.emit("sessions-changed", ());
        changed(app);
        app.state::<crate::sessions::Sessions>().update_attention(app);
    }

    /// One notification per new request there, as for this computer's own.
    fn announce(&self, app: &AppHandle) {
        let texts = strings(app);
        let open: Vec<(LinkedSession, Request)> = self.sessions(app).into_iter().filter_map(|row| row.request.clone().map(|request| (row, request))).collect();
        let key = |row: &LinkedSession, request: &Request| format!("{}/{}", row.machine, request.id);
        let new: Vec<&(LinkedSession, Request)> = {
            let mut inner = self.inner.lock().unwrap();
            inner.notified.retain(|known| open.iter().any(|(row, request)| *known == key(row, request)));
            open.iter().filter(|(row, request)| inner.notified.insert(key(row, request))).collect()
        };
        for (row, request) in new {
            approvals::journal_asked(request, Some(&row.computer));
            let place = [Some(row.computer.clone()), request.project.clone().filter(|p| !p.is_empty())].into_iter().flatten().collect::<Vec<_>>().join(" · ");
            let _ = app.notification().builder().title(request.title(&texts)).body(format!("{place} · {}", request.text())).show();
        }
    }

    /// The links to show sessions of: on the line, and not the same computer already connected over SSH.
    fn online(&self, app: &AppHandle) -> Vec<(LinkRecord, HubState)> {
        let Some(client) = self.client() else { return Vec::new() };
        client.links().into_iter().filter(|link| !via_ssh(app, &link.hub)).filter_map(|link| client.state(&link.pairing).filter(|state| state.online).map(|state| (link, state))).collect()
    }

    /// The linked computers' sessions, each computer's as the panel sorts this one's. Closed ones too: `is_shown`.
    pub fn sessions(&self, app: &AppHandle) -> Vec<LinkedSession> {
        let mut all = Vec::new();
        for (link, state) in self.online(app) {
            let mut rows = linked_sessions(&state, &link.hub);
            rows.sort_by_key(|row| (row.state != State::Waiting, std::cmp::Reverse(row.session.updated_at)));
            all.extend(rows);
        }
        all
    }

    pub fn any_waiting(&self, app: &AppHandle) -> bool {
        self.sessions(app).iter().any(|row| row.state == State::Waiting)
    }

    /// The colour of a linked computer, after those of Settings.
    pub fn color(&self, app: &AppHandle, machine: &str) -> usize {
        let before = crate::remote::machines(app).len();
        let place = self.client().and_then(|client| client.links().iter().position(|link| machine_id(&link.hub) == machine)).unwrap_or(0);
        (before + place) % crate::remote::COLORS
    }

    fn link(&self, machine: &str) -> Option<(LinkClient, LinkRecord)> {
        let client = self.client()?;
        let link = client.links().into_iter().find(|link| machine_id(&link.hub) == machine)?;
        Some((client, link))
    }

    pub fn session(&self, machine: &str, session: &str) -> Option<LinkedSession> {
        let (client, link) = self.link(machine)?;
        linked_sessions(&client.state(&link.pairing)?, &link.hub).into_iter().find(|row| row.session.id == session)
    }

    /// The open request with this id there, and the computer's name.
    pub fn request(&self, machine: &str, id: &str) -> Option<(Request, String)> {
        let (client, link) = self.link(machine)?;
        let request = linked_sessions(&client.state(&link.pairing)?, &link.hub).into_iter().filter_map(|row| row.request).find(|request| request.id == id)?;
        Some((request, link.hub.name))
    }

    /// «Разрешить» / «Отклонить», or the answers to a question. Waits for that computer.
    pub fn decide(&self, app: &AppHandle, machine: &str, id: &str, allow: bool, answers: Option<&[String]>) -> Result<(), String> {
        let missing = || strings(app).t("Тот компьютер не ответил.").to_owned();
        let (client, link) = self.link(machine).ok_or_else(missing)?;
        if client.answer(id, allow, answers, &link.pairing) { Ok(()) } else { Err(missing()) }
    }

    fn ask(&self, machine: &str, t: MessageType, body: Vec<(&str, Out)>, seconds: u64) -> Option<Message> {
        let (client, link) = self.link(machine)?;
        client.request(t, Out::object(body), &link.pairing, Duration::from_secs(seconds))
    }

    /// A message into a session there, or «Стоп» (`text` None).
    pub fn into_session(&self, app: &AppHandle, machine: &str, session: &str, text: Option<&str>) -> Result<(), String> {
        let mut body = vec![("session", Out::str(session))];
        if let Some(text) = text {
            body.push(("text", Out::str(text)));
        }
        let t = if text.is_some() { MessageType::SessionSend } else { MessageType::SessionInterrupt };
        into_session_refusal(self.ask(machine, t, body, 10).as_ref(), &strings(app)).map_or(Ok(()), Err)
    }

    /// A session closed there goes on there, with the message: its AI Hub Bar runs it.
    pub fn resume(&self, app: &AppHandle, machine: &str, session: &str, text: &str, when_limit: Option<&str>) -> StartAnswer {
        let mut body = vec![("session", Out::str(session)), ("text", Out::str(text))];
        if let Some(when_limit) = when_limit {
            body.push(("when_limit", Out::str(when_limit)));
        }
        start_answer(self.ask(machine, MessageType::SessionResume, body, 30).as_ref(), true, &strings(app))
    }

    /// The conversation as it is there now; its lines only when it isn't at `known`. Waits for that computer.
    pub fn conversation(&self, app: &AppHandle, machine: &str, session: &str, known: Option<i64>) -> Result<(LinkedSession, Option<(i64, Vec<transcript::Line>)>), String> {
        let texts = strings(app);
        let row = self.session(machine, session).ok_or_else(|| texts.t("Тот компьютер не на связи.").to_owned())?;
        let Some(rev) = row.log_rev else { return Ok((row, None)) };
        let (_, link) = self.link(machine).ok_or_else(|| texts.t("Тот компьютер не на связи.").to_owned())?;
        let key = (link.pairing.clone(), session.to_owned());
        let kept = self.inner.lock().unwrap().logs.get(&key).cloned().unwrap_or_default();
        if kept.rev >= rev && !kept.lines.is_empty() {
            let lines = (known != Some(kept.rev)).then(|| (kept.rev, kept.lines.into_values().collect()));
            return Ok((row, lines));
        }
        let fresh = read_log(kept, |before, after| {
            let mut body = vec![("session", Out::str(session))];
            if let Some(before) = before {
                body.push(("before", Out::Integer(before as i64)));
            }
            if let Some(after) = after {
                body.push(("after", Out::Integer(after as i64)));
            }
            let reply = self.ask(machine, MessageType::SessionLog, body, 10).ok_or_else(|| texts.t("Тот компьютер не ответил.").to_owned())?;
            log_page(&reply).ok_or_else(|| into_session_refusal(Some(&reply), &texts).unwrap_or_default())
        })?;
        let lines = (known != Some(fresh.rev)).then(|| (fresh.rev, fresh.lines.values().cloned().collect()));
        self.inner.lock().unwrap().logs.insert(key, fresh);
        Ok((row, lines))
    }
}

/// Whether the same computer is connected over SSH: its sessions are shown from there.
fn via_ssh(app: &AppHandle, hub: &LinkedHub) -> bool {
    let reported = app.state::<crate::AppState>().settings.lock().unwrap().remote_computer_ids.clone();
    let remote = app.state::<crate::remote::Remote>();
    crate::remote::machines(app).iter().any(|machine| machine.is_on && remote.connected(&machine.id) && reported.get(&machine.id).is_some_and(|id| id.eq_ignore_ascii_case(&hub.computer)))
}

/// Shown in the panel's list: as this computer's own, an ended one for a while only.
pub fn is_shown(row: &LinkedSession) -> bool {
    sessions::is_visible(&row.session, (row.state != State::Ended).then_some(true), Utc::now())
}

// «Компьютеры»

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LinksView {
    on: bool,
    links: Vec<LinkCard>,
    step: Step,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LinkCard {
    pairing: String,
    name: String,
    color: usize,
    online: bool,
    /// «на связи · через интернет», «не на связи».
    status: String,
    /// Agents a session or a task can go to there: (`claude`, «Claude Code»).
    agents: Vec<(&'static str, &'static str)>,
    /// Background tasks are allowed there.
    background: bool,
    /// (key, name).
    projects: Vec<(String, String)>,
    runs: Vec<LinkedRun>,
}

#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct LinkedRun {
    id: String,
    project: String,
    /// The CSS state, as the cards of the computers over SSH have it.
    state: &'static str,
    state_title: String,
    running: bool,
    detail: Option<String>,
}

pub fn linked_runs(state: &HubState, hub: &LinkedHub, texts: &Strings) -> Vec<LinkedRun> {
    let mut items: Vec<&Value> = state.items("runs").filter(|item| is_own(item, hub)).collect();
    let started = |item: &Value| item.get("started_at").and_then(safe_integer).unwrap_or(0);
    items.sort_by_key(|item| (text(item, "state") != Some("running"), -started(item)));
    items
        .into_iter()
        .filter_map(|item| {
            let running = text(item, "state")? == "running";
            let (state, title) = match text(item, "state")? {
                "running" if flag(item, "paused_by_limit") => ("running", texts.t("на паузе до сброса лимита")),
                "running" => ("running", texts.t("в фоне")),
                "succeeded" => ("done", texts.t("готово")),
                "stopped" => ("ended", texts.t("остановлено")),
                _ => ("error", texts.t("ошибка")),
            };
            let said = if running { text(item, "task") } else { text(item, "summary").or(text(item, "task")) };
            Some(LinkedRun {
                id: text(item, "id")?.to_owned(),
                project: text(item, "project")?.to_owned(),
                state,
                state_title: title.to_owned(),
                running,
                detail: said.map(str::to_owned),
            })
        })
        .collect()
}

#[tauri::command(async)]
pub fn links_view(app: AppHandle) -> LinksView {
    let (links, texts) = (app.state::<Links>(), strings(&app));
    let step = links.inner.lock().unwrap().step.clone();
    let on = crate::phones::is_on(&app);
    let Some(client) = links.client().filter(|_| on) else { return LinksView { on, links: Vec::new(), step } };
    let cards = client
        .links()
        .into_iter()
        .map(|link| {
            let state = client.state(&link.pairing).unwrap_or_default();
            let computer = state.items("computers").find(|item| text(item, "id").is_some_and(|id| id.eq_ignore_ascii_case(&link.hub.computer)));
            let has = |agent: &str| computer.and_then(|c| c.get("agents")).is_some_and(|agents| flag(agents, agent));
            let status = match (state.online, state.route) {
                _ if via_ssh(&app, &link.hub) => texts.t("на связи по SSH").to_owned(),
                (true, Some(Route::Lan)) => format!("{} · {}", texts.t("на связи"), texts.t("напрямую")),
                (true, _) => format!("{} · {}", texts.t("на связи"), texts.t("через интернет")),
                _ => texts.t("не на связи").to_owned(),
            };
            let projects = computer.and_then(|c| c.get("projects")?.as_array()).into_iter().flatten().filter_map(|p| Some((text(p, "key")?.to_owned(), text(p, "name")?.to_owned()))).collect();
            LinkCard {
                color: links.color(&app, &machine_id(&link.hub)),
                name: link.hub.name.clone(),
                online: state.online,
                status,
                agents: [("claude", "Claude Code"), ("codex", "Codex")].into_iter().filter(|(id, _)| has(id)).collect(),
                background: computer.is_some_and(|c| flag(c, "background_allowed")),
                projects,
                runs: linked_runs(&state, &link.hub, &texts),
                pairing: link.pairing,
            }
        })
        .collect();
    LinksView { on, links: cards, step }
}

/// «Связать»: with the code copied on the other computer.
#[tauri::command]
pub fn links_pair(app: AppHandle, code: String) {
    let links = app.state::<Links>().inner().clone();
    if !crate::phones::is_on(&app) {
        return;
    }
    let cancelled = Arc::new(AtomicBool::new(false));
    {
        let mut inner = links.inner.lock().unwrap();
        inner.pairing.store(true, Ordering::Relaxed);
        (inner.pairing, inner.step) = (cancelled.clone(), Step::Connecting);
    }
    changed(&app);
    std::thread::spawn(move || {
        let set = |step: Step| {
            // A pairing given up has no say in what is shown.
            if !cancelled.load(Ordering::Relaxed) {
                links.inner.lock().unwrap().step = step;
                changed(&app);
            }
        };
        let step = match links.running(&app) {
            Ok(client) => match client.pair(&code, &|digits| set(Step::Digits { digits: digits.to_owned() }), &cancelled) {
                Ok(link) => Step::Linked { name: link.hub.name },
                Err(failure) => {
                    eprintln!("Links: not linked: {failure:?}");
                    Step::Failed { text: failure_text(&failure, &strings(&app)) }
                }
            },
            Err(text) => Step::Failed { text },
        };
        set(step);
    });
}

/// The window of «Связать» closed.
#[tauri::command]
pub fn links_cancel(app: AppHandle) {
    let links = app.state::<Links>();
    {
        let mut inner = links.inner.lock().unwrap();
        inner.pairing.store(true, Ordering::Relaxed);
        inner.step = Step::Idle;
    }
    changed(&app);
}

#[tauri::command]
pub fn links_unpair(app: AppHandle, pairing: String) {
    let Some(client) = app.state::<Links>().client() else { return };
    let Some(link) = client.links().into_iter().find(|link| link.pairing == pairing) else { return };
    journal::record(Kind::ComputerUnlinked, journal::Entry::new().by(Origin::HERE).computer(Some(&link.hub.name)));
    client.unpair(&pairing);
}

/// What the person wants started there.
#[derive(serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StartOrder {
    pairing: String,
    project: String,
    agent: String,
    /// A session to talk to, not a background task.
    session: bool,
    text: String,
    when_limit: Option<String>,
    worktree: Option<String>,
}

#[tauri::command(async)]
pub fn links_start(app: AppHandle, order: StartOrder) -> StartAnswer {
    let texts = strings(&app);
    let said = order.text.trim();
    let (limit, t, seconds) = if order.session { (16_000, MessageType::SessionStart, 30) } else { (4_000, MessageType::TaskStart, 75) };
    let found = app.state::<Links>().client().and_then(|client| {
        let link = client.links().into_iter().find(|link| link.pairing == order.pairing)?;
        // The hub's own id as its state writes it.
        let state = client.state(&link.pairing)?;
        let computer = state.items("computers").filter_map(|item| text(item, "id")).find(|id| id.eq_ignore_ascii_case(&link.hub.computer))?.to_owned();
        Some((client, link, computer))
    });
    let Some((client, link, computer)) = found.filter(|_| !said.is_empty()) else { return start_answer(None, false, &texts) };
    let mut body = vec![
        ("computer", Out::str(computer)),
        ("project", Out::str(&order.project)),
        ("agent", Out::str(&order.agent)),
        ("text", Out::str(said.chars().take(limit).collect::<String>())),
    ];
    body.extend(order.when_limit.as_deref().map(|answer| ("when_limit", Out::str(answer))));
    body.extend(order.worktree.as_deref().filter(|_| !order.session).map(|answer| ("worktree", Out::str(answer))));
    let reply = client.request(t, Out::object(body), &link.pairing, Duration::from_secs(seconds));
    let answer = start_answer(reply.as_ref(), false, &texts);
    if answer.started {
        let kind = if order.session { Kind::SessionStarted } else { Kind::TaskStarted };
        let mut entry = journal::Entry::new().by(Origin::HERE).computer(Some(&link.hub.name)).title(journal::line(said, 200));
        if let Some(id) = reply.as_ref().and_then(|reply| reply.b.get("id")).and_then(Value::as_str) {
            entry = entry.key(journal::session_key(id));
        }
        journal::record(kind, entry);
    }
    answer
}

/// «Остановить» a background task there.
#[tauri::command(async)]
pub fn links_stop_run(app: AppHandle, pairing: String, id: String) -> Result<(), String> {
    let missing = || strings(&app).t("Тот компьютер не ответил.").to_owned();
    let client = app.state::<Links>().client().ok_or_else(missing)?;
    let reply = client.request(MessageType::RunStop, Out::object(vec![("id", Out::str(id))]), &pairing, Duration::from_secs(10)).ok_or_else(missing)?;
    if is_ok(&reply) { Ok(()) } else { Err(strings(&app).t("Не получилось").to_owned()) }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hub() -> LinkedHub {
        LinkedHub { device: "0123456789abcdef".into(), name: "MacBook Air".into(), computer: "C0FFEE00-0000-4000-8000-000000000001".into() }
    }

    fn state(collections: &[(&str, Value)]) -> HubState {
        let items = |list: &Value| list.as_array().unwrap().iter().map(|item| (item["id"].as_str().unwrap().to_owned(), item.clone())).collect();
        HubState { online: true, collections: collections.iter().map(|(name, list)| ((*name).to_owned(), items(list))).collect(), ..HubState::default() }
    }

    fn message(t: MessageType, body: Value) -> Message {
        Message { t, id: "0".repeat(32), re: None, at: 0, b: body.as_object().unwrap().clone() }
    }

    #[test]
    fn another_computers_sessions_read_as_any_others() {
        let now = Utc::now().timestamp();
        let own = "c0ffee00-0000-4000-8000-000000000001";
        let state = state(&[
            (
                "sessions",
                json!([
                    {"id": "s1", "computer": own, "agent": "claude", "project": "Ambo", "state": "waiting", "task": "Починить вход", "updated_at": now, "started_at": now - 60, "context_percent": 82.5, "log_rev": 1200, "writable": true, "title": "Вход", "pinned": true},
                    {"id": "s2", "computer": own, "agent": "codex", "project": "Site", "state": "stuck", "updated_at": now},
                    {"id": "s3", "computer": own, "agent": "claude", "project": "Old", "state": "ended", "updated_at": now - 86_400 * 3, "resumable": true},
                    {"id": "w1", "computer": "worker", "agent": "claude", "state": "running", "updated_at": now},
                    {"id": "../x", "computer": own, "state": "running", "updated_at": now},
                ]),
            ),
            ("requests", json!([{"id": "r1", "session": "s1", "computer": own, "agent": "claude", "project": "Ambo", "tool": "Bash", "summary": "npm test", "created_at": now, "expires_at": now + 300}])),
        ]);
        let rows = linked_sessions(&state, &hub());
        assert_eq!(rows.iter().map(|row| row.session.id.as_str()).collect::<Vec<_>>(), ["s1", "s2", "s3"]);
        let first = &rows[0];
        assert_eq!((first.machine.as_str(), first.computer.as_str(), first.state), ("link:c0ffee00-0000-4000-8000-000000000001", "MacBook Air", State::Waiting));
        assert_eq!((first.context, first.log_rev, first.writable, first.session.pinned), (Some(0.825), Some(1200), true, true));
        assert_eq!((first.session.title.as_deref(), first.session.task.as_deref()), (Some("Вход"), Some("Починить вход")));
        assert_eq!(first.request.as_ref().map(Request::text).as_deref(), Some("Bash: npm test"));
        assert_eq!(rows[1].state, State::Running);
        assert!(is_shown(&rows[0]) && is_shown(&rows[1]) && !is_shown(&rows[2]) && rows[2].resumable);
    }

    #[test]
    fn answers_are_read_in_words() {
        let texts = Strings::default();
        let reply = |body: Value| message(MessageType::Reply, body);
        assert!(start_answer(Some(&reply(json!({"ok": true, "id": "r"}))), false, &texts).started);
        let asked = start_answer(Some(&reply(json!({"ok": false, "question": {"kind": "limit", "text": "Лимит 95 %"}}))), false, &texts);
        assert_eq!((asked.question, asked.error), (Some(("limit".into(), "Лимит 95 %".into())), None));
        let code = |code: &str| reply(json!({"ok": false, "error": {"code": code}}));
        assert_eq!(start_answer(Some(&code("not_found")), false, &texts).error.as_deref(), Some("Такого проекта или агента там нет."));
        assert_eq!(start_answer(Some(&code("not_found")), true, &texts).error.as_deref(), Some("Этой сессии или её папки там уже нет."));
        assert_eq!(start_answer(None, true, &texts).error.as_deref(), Some("Тот компьютер не ответил."));
        assert_eq!(into_session_refusal(Some(&reply(json!({"ok": true}))), &texts), None);
        assert_eq!(into_session_refusal(Some(&code("not_found")), &texts).as_deref(), Some("Этой сессии там уже нет."));
    }

    #[test]
    fn a_conversation_is_read_by_pages_and_then_only_what_is_new() {
        let line = |n: usize| json!({"n": n, "kind": "assistant", "text": format!("t{n}")});
        // A file of `count` lines, answered three at a time.
        let hub = |count: usize, rev: i64| {
            move |before: Option<usize>, after: Option<usize>| {
                let (from, to) = match after {
                    Some(after) => (after + 1, (after + 4).min(count)),
                    None => { let to = before.unwrap_or(count); (to.saturating_sub(3), to) }
                };
                let more = if after.is_some() { to < count } else { from > 0 };
                let lines: Vec<Value> = (from..to).map(line).collect();
                log_page(&message(MessageType::SessionLog, json!({"lines": lines, "more": more, "rev": rev}))).ok_or_else(String::new)
            }
        };
        let numbers = |log: &Log| log.lines.keys().copied().collect::<Vec<_>>();
        let log = read_log(Log::default(), hub(7, 70)).unwrap();
        assert_eq!((numbers(&log), log.rev), ((0..7).collect::<Vec<_>>(), 70));
        let log = read_log(log, hub(15, 150)).unwrap();
        assert_eq!((numbers(&log), log.rev), ((0..15).collect::<Vec<_>>(), 150));
        // A long one: the newest pages only. Written anew: read from its end again.
        assert_eq!(numbers(&read_log(Log::default(), hub(100, 1)).unwrap()), (88..100).collect::<Vec<_>>());
        assert_eq!(numbers(&read_log(log, hub(2, 20)).unwrap()), [0, 1]);
        assert!(read_log(Log::default(), |_, _| Err("away".into())).is_err());
    }

    #[test]
    fn tasks_there_running_first() {
        let texts = Strings::default();
        let run = |id: &str, state: &str, at: i64| json!({"id": id, "computer": hub().computer, "project": "Ambo", "task": "Тесты", "state": state, "started_at": at, "summary": if state == "running" { Value::Null } else { json!("Готово") }});
        let runs = linked_runs(&state(&[("runs", json!([run("a", "succeeded", 30), run("b", "running", 10), run("c", "timed_out", 20)]))]), &hub(), &texts);
        assert_eq!(runs.iter().map(|r| (r.id.as_str(), r.state, r.detail.as_deref())).collect::<Vec<_>>(), [("b", "running", Some("Тесты")), ("a", "done", Some("Готово")), ("c", "error", Some("Готово"))]);
    }
}
