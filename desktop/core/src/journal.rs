//! «Журнал» (the Mac's `ActionJournal`, #860, #863): one record for each thing done through AI Hub Bar — a task
//! started, a permission answered, a phone paired — with who did it and the keys that tie records into one story. The
//! text log stays English lines for looking for a fault; this is the person's own record. The file is the Mac's
//! format, one JSON line per record (`journal/journal.jsonl` in the data folder), appended by the app and by its MCP
//! server (another process); past 2 MB it becomes `journal.1.jsonl` and the one before is gone.

use serde::{Deserialize, Serialize};
use std::collections::HashSet;
use std::io::Write;
use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Kind {
    TaskStarted,
    TaskFinished,
    TaskStopAsked,
    TaskQueued,
    BatchStarted,
    SessionStarted,
    SessionEnded,
    AgentAsked,
    AgentDecided,
    PermissionAsked,
    PermissionAnswered,
    PhonePaired,
    PhoneUnpaired,
    ComputerLinked,
    ComputerUnlinked,
    HostKeyTrusted,
    HooksChanged,
    SettingsImported,
    KeyChanged,
    /// Anything else done through the app with no kind of its own yet: its words, or its line of the text log.
    Other,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::TaskStarted => "taskStarted",
            Kind::TaskFinished => "taskFinished",
            Kind::TaskStopAsked => "taskStopAsked",
            Kind::TaskQueued => "taskQueued",
            Kind::BatchStarted => "batchStarted",
            Kind::SessionStarted => "sessionStarted",
            Kind::SessionEnded => "sessionEnded",
            Kind::AgentAsked => "agentAsked",
            Kind::AgentDecided => "agentDecided",
            Kind::PermissionAsked => "permissionAsked",
            Kind::PermissionAnswered => "permissionAnswered",
            Kind::PhonePaired => "phonePaired",
            Kind::PhoneUnpaired => "phoneUnpaired",
            Kind::ComputerLinked => "computerLinked",
            Kind::ComputerUnlinked => "computerUnlinked",
            Kind::HostKeyTrusted => "hostKeyTrusted",
            Kind::HooksChanged => "hooksChanged",
            Kind::SettingsImported => "settingsImported",
            Kind::KeyChanged => "keyChanged",
            Kind::Other => "other",
        }
    }

    /// A decision about the record before it rather than a step of its own: the thread draws it beside that step.
    pub fn is_decision(self) -> bool {
        matches!(self, Kind::AgentDecided | Kind::PermissionAnswered)
    }
}

/// Who did it. `mac` is the person at this computer (the Mac's name for it, kept for the phone's protocol).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Place {
    Mac,
    /// An agent through MCP.
    Agent,
    Phone,
    Telegram,
    /// AI Hub Bar by itself: a queue, a time limit, the limit guard.
    App,
}

impl Place {
    pub fn name(self) -> &'static str {
        match self {
            Place::Mac => "mac",
            Place::Agent => "agent",
            Place::Phone => "phone",
            Place::Telegram => "telegram",
            Place::App => "app",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Origin {
    pub place: Place,
    /// The phone's name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
}

impl Origin {
    pub const HERE: Origin = Origin { place: Place::Mac, name: None };
    pub const AGENT: Origin = Origin { place: Place::Agent, name: None };
    pub const TELEGRAM: Origin = Origin { place: Place::Telegram, name: None };
    pub const APP: Origin = Origin { place: Place::App, name: None };

    pub fn phone(name: &str) -> Origin {
        Origin { place: Place::Phone, name: Some(line(name, 64)) }
    }
}

/// How it ended, for the kinds that end one way or another.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Outcome {
    Allowed,
    Denied,
    /// A question with options answered by choosing.
    Answered,
    Succeeded,
    Failed,
    Stopped,
    TimedOut,
    /// The cancel window passed with nobody pressing «Отменить».
    NotCancelled,
    On,
    Off,
}

impl Outcome {
    pub fn name(self) -> &'static str {
        match self {
            Outcome::Allowed => "allowed",
            Outcome::Denied => "denied",
            Outcome::Answered => "answered",
            Outcome::Succeeded => "succeeded",
            Outcome::Failed => "failed",
            Outcome::Stopped => "stopped",
            Outcome::TimedOut => "timedOut",
            Outcome::NotCancelled => "notCancelled",
            Outcome::On => "on",
            Outcome::Off => "off",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Event {
    pub id: String,
    /// Seconds since 1970, as the Mac writes it.
    pub at: f64,
    pub kind: Kind,
    pub origin: Origin,
    /// What ties records into one story: `s:<session or run id>`, `agent:<id>`, `ask:<request id>`, `queue:<id>`,
    /// `batch:<id>`. Records that share a key, directly or through others, are one thread.
    #[serde(default)]
    pub keys: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    /// Another computer's name; none on this one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub computer: Option<String>,
    /// The task's title, the tool asked for, the phone's or the file's name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    /// One more line: the command a permission was for, a pull request, why it failed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub result: Option<Outcome>,
}

pub fn session_key(id: &str) -> String {
    format!("s:{id}")
}
pub fn agent_key(id: &str) -> String {
    format!("agent:{id}")
}
pub fn ask_key(id: &str) -> String {
    format!("ask:{id}")
}
pub fn queue_key(id: &str) -> String {
    format!("queue:{id}")
}
pub fn batch_key(id: &str) -> String {
    format!("batch:{id}")
}

/// One line, no invisible or direction-changing characters, cut with a mark.
pub fn line(text: &str, limit: usize) -> String {
    crate::approvals::shown(text, limit)
}

/// What a record says, before it is written: the fields the call sites fill.
#[derive(Clone, Debug, Default)]
pub struct Entry {
    /// Who did it, when the call site knows better than the work under way (`with`).
    pub origin: Option<Origin>,
    pub keys: Vec<String>,
    pub project: Option<String>,
    pub computer: Option<String>,
    pub title: Option<String>,
    pub detail: Option<String>,
    pub result: Option<Outcome>,
}

impl Entry {
    pub fn new() -> Entry {
        Entry::default()
    }
    pub fn by(mut self, origin: Origin) -> Entry {
        self.origin = Some(origin);
        self
    }
    pub fn key(mut self, key: impl Into<String>) -> Entry {
        self.keys.push(key.into());
        self
    }
    pub fn project(mut self, project: impl Into<String>) -> Entry {
        self.project = Some(project.into());
        self
    }
    /// The project's name from its folder: the folder's last part.
    pub fn folder(self, folder: &str) -> Entry {
        let name = folder.trim_end_matches(['/', '\\']).rsplit(['/', '\\']).next().unwrap_or(folder).to_owned();
        self.project(name)
    }
    pub fn computer(mut self, computer: Option<&str>) -> Entry {
        self.computer = computer.map(str::to_owned);
        self
    }
    pub fn title(mut self, title: impl Into<String>) -> Entry {
        self.title = Some(title.into());
        self
    }
    pub fn detail(mut self, detail: impl Into<String>) -> Entry {
        self.detail = Some(detail.into());
        self
    }
    pub fn result(mut self, result: Outcome) -> Entry {
        self.result = Some(result);
        self
    }
}

pub const FILE_NAME: &str = "journal.jsonl";
pub const OLDER_NAME: &str = "journal.1.jsonl";
/// Past this the file becomes the older one: about 20 000 records in all.
pub const MAX_FILE_SIZE: u64 = 2_000_000;

pub fn directory() -> PathBuf {
    crate::paths::data_dir().join("journal")
}

/// Unit tests write nothing to the person's journal (only to a folder they give).
fn is_off() -> bool {
    cfg!(test) || std::env::var_os("AIHUBBAR_NO_JOURNAL").is_some()
}

fn now_seconds() -> f64 {
    chrono::Utc::now().timestamp_millis() as f64 / 1000.0
}

thread_local! {
    static ORIGIN: std::cell::RefCell<Origin> = const { std::cell::RefCell::new(Origin::HERE) };
    static THREAD: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(Vec::new()) };
}

/// Runs `work` as done by `origin`, every record made inside on this thread tied to `keys` too (the Mac's
/// `ActionJournal.$origin` / `$thread`): the place that takes a phone's or Telegram's command, a queue, a batch.
pub fn with<R>(origin: Origin, keys: &[String], work: impl FnOnce() -> R) -> R {
    let before = ORIGIN.with(|o| o.replace(origin));
    let added = THREAD.with(|t| {
        let mut t = t.borrow_mut();
        let length = t.len();
        t.extend(keys.iter().cloned());
        length
    });
    struct Restore(Option<Origin>, usize);
    impl Drop for Restore {
        fn drop(&mut self) {
            if let Some(origin) = self.0.take() {
                ORIGIN.with(|o| *o.borrow_mut() = origin);
            }
            THREAD.with(|t| t.borrow_mut().truncate(self.1));
        }
    }
    let _restore = Restore(Some(before), added);
    work()
}

/// Who the work under way on this thread is done for.
pub fn current_origin() -> Origin {
    ORIGIN.with(|o| o.borrow().clone())
}

/// Makes the record and appends it to the journal. Never fails the action it records: a write that fails is logged.
pub fn record(kind: Kind, mut entry: Entry) -> Event {
    let origin = entry.origin.take().unwrap_or_else(current_origin);
    THREAD.with(|t| entry.keys.extend(t.borrow().iter().cloned()));
    let event = make(kind, origin, entry, now_seconds());
    if !is_off() {
        if let Err(error) = append(&event, &directory()) {
            eprintln!("journal: {error}");
        }
    }
    event
}

/// The same at a time of its own: a request or a session seen later than it began.
pub fn record_at(kind: Kind, mut entry: Entry, at: f64) -> Event {
    let origin = entry.origin.take().unwrap_or_else(current_origin);
    THREAD.with(|t| entry.keys.extend(t.borrow().iter().cloned()));
    let event = make(kind, origin, entry, at);
    if !is_off() {
        if let Err(error) = append(&event, &directory()) {
            eprintln!("journal: {error}");
        }
    }
    event
}

pub fn make(kind: Kind, origin: Origin, entry: Entry, at: f64) -> Event {
    let short = |text: Option<String>, limit: usize| text.map(|t| line(&t, limit)).filter(|t| !t.is_empty());
    let mut keys: Vec<String> = Vec::new();
    for key in entry.keys {
        if !keys.contains(&key) {
            keys.push(key);
        }
    }
    Event {
        id: crate::runs::new_id().to_lowercase(),
        at,
        kind,
        origin,
        keys,
        project: short(entry.project, 80),
        computer: short(entry.computer, 80),
        title: short(entry.title, 120),
        detail: short(entry.detail, 160),
        result: entry.result,
    }
}

/// One write on a file opened for appending: two processes never tear each other's lines.
pub fn append(event: &Event, directory: &Path) -> std::io::Result<()> {
    let mut line = serde_json::to_vec(event).map_err(std::io::Error::other)?;
    line.push(b'\n');
    std::fs::create_dir_all(directory)?;
    let file = directory.join(FILE_NAME);
    if std::fs::metadata(&file).is_ok_and(|m| m.len() > MAX_FILE_SIZE) {
        let older = directory.join(OLDER_NAME);
        let _ = std::fs::remove_file(&older);
        let _ = std::fs::rename(&file, &older);
    }
    let mut options = std::fs::OpenOptions::new();
    options.append(true).create(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(&file)?.write_all(&line)
}

/// When the journal last changed, to read it again only then.
pub fn stamp(directory: &Path) -> Option<std::time::SystemTime> {
    std::fs::metadata(directory.join(FILE_NAME)).and_then(|m| m.modified()).ok()
}

/// Every record kept, oldest first. A line this version can't read (a newer version's kind, a torn line) is skipped; a
/// request or a session seen again after a restart counts once; a background task's session is told as the task.
pub fn load(directory: &Path) -> Vec<Event> {
    let mut events: Vec<Event> = Vec::new();
    let mut once: HashSet<String> = HashSet::new();
    let mut tasks: HashSet<String> = HashSet::new();
    for name in [OLDER_NAME, FILE_NAME] {
        let Ok(bytes) = std::fs::read(directory.join(name)) else { continue };
        for line in bytes.split(|b| *b == b'\n') {
            let Ok(event) = serde_json::from_slice::<Event>(line) else { continue };
            let prefix = match event.kind {
                Kind::PermissionAsked => Some("ask:"),
                Kind::SessionStarted | Kind::SessionEnded => Some("s:"),
                _ => None,
            };
            if let Some(key) = prefix.and_then(|p| event.keys.iter().find(|k| k.starts_with(p))) {
                if !once.insert(format!("{}{key}", event.kind.name())) {
                    continue;
                }
            }
            if matches!(event.kind, Kind::TaskStarted | Kind::TaskFinished) {
                tasks.extend(event.keys.iter().filter(|k| k.starts_with("s:")).cloned());
            }
            events.push(event);
        }
    }
    events.retain(|e| !(matches!(e.kind, Kind::SessionStarted | Kind::SessionEnded) && e.keys.iter().any(|k| tasks.contains(k))));
    events.sort_by(|a, b| a.at.total_cmp(&b.at));
    events
}

pub fn clear(directory: &Path) {
    for name in [FILE_NAME, OLDER_NAME] {
        let _ = std::fs::remove_file(directory.join(name));
    }
}

/// The story a record is part of: every record tied to it by a shared key, directly or through others, oldest first.
pub fn thread<'a>(event: &Event, events: &'a [Event]) -> Vec<&'a Event> {
    let mut keys: HashSet<&str> = event.keys.iter().map(String::as_str).collect();
    if keys.is_empty() {
        return events.iter().filter(|e| e.id == event.id).collect();
    }
    let mut taken: HashSet<&str> = HashSet::from([event.id.as_str()]);
    let mut grew = true;
    while grew {
        grew = false;
        for other in events {
            if !taken.contains(other.id.as_str()) && other.keys.iter().any(|k| keys.contains(k.as_str())) {
                taken.insert(other.id.as_str());
                keys.extend(other.keys.iter().map(String::as_str));
                grew = true;
            }
        }
    }
    events.iter().filter(|e| taken.contains(e.id.as_str())).collect()
}

/// A thread as it is drawn: each step with the decisions made about it.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Step {
    pub event: Event,
    pub decisions: Vec<Event>,
}

/// A decision goes beside the nearest earlier step that shares a key with it; with none kept, it stands as a step.
pub fn steps(thread: &[&Event]) -> Vec<Step> {
    let mut steps: Vec<Step> = Vec::new();
    for event in thread {
        let shares = |step: &Step| step.event.keys.iter().any(|k| event.keys.contains(k));
        match steps.iter().rposition(shares).filter(|_| event.kind.is_decision()) {
            Some(index) => steps[index].decisions.push((*event).clone()),
            None => steps.push(Step { event: (*event).clone(), decisions: Vec::new() }),
        }
    }
    steps
}

/// «Журнал»'s filters, as the Mac's window and the phone ask for them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Filter {
    All,
    Tasks,
    Access,
    Other,
}

impl Filter {
    pub fn parse(text: &str) -> Option<Filter> {
        match text {
            "all" => Some(Filter::All),
            "tasks" => Some(Filter::Tasks),
            "access" => Some(Filter::Access),
            "other" => Some(Filter::Other),
            _ => None,
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Filter::All => "all",
            Filter::Tasks => "tasks",
            Filter::Access => "access",
            Filter::Other => "other",
        }
    }

    pub fn takes(self, kind: Kind) -> bool {
        let task = matches!(
            kind,
            Kind::TaskStarted
                | Kind::TaskFinished
                | Kind::TaskStopAsked
                | Kind::AgentAsked
                | Kind::AgentDecided
                | Kind::TaskQueued
                | Kind::BatchStarted
                | Kind::SessionStarted
                | Kind::SessionEnded
        );
        match self {
            Filter::All => true,
            Filter::Tasks => task,
            Filter::Other => kind == Kind::Other,
            Filter::Access => !task && kind != Kind::Other,
        }
    }
}

/// `journal`: a page of «Журнал» for the phone, newest first — the records older than `before` (none when nobody has
/// that id) that the filter keeps, each text one line cut as the protocol's README «Журнал» says; fields in the Mac's
/// order.
pub fn page(events: &[Event], before: Option<&str>, filter: Filter, size: usize) -> crate::mobile::encoding::Out {
    use crate::mobile::encoding::Out;
    let mut older: Vec<&Event> = events.iter().collect();
    older.sort_by(|a, b| b.at.total_cmp(&a.at));
    if let Some(before) = before {
        match older.iter().position(|e| e.id == before) {
            Some(index) => {
                older.drain(..=index);
            }
            None => return Out::object(vec![("filter", Out::str(filter.name())), ("events", Out::Array(Vec::new())), ("more", Out::Bool(false))]),
        }
    }
    let shown: Vec<&Event> = older.into_iter().filter(|e| filter.takes(e.kind)).take(size + 1).collect();
    let items: Vec<Out> = shown
        .iter()
        .take(size)
        .map(|event| {
            let mut origin = vec![("place", Out::str(event.origin.place.name()))];
            if let Some(name) = event.origin.name.as_deref().filter(|n| !n.is_empty()) {
                origin.push(("name", Out::str(line(name, 64))));
            }
            let mut fields = vec![
                ("id", Out::str(event.id.clone())),
                ("at", Out::Integer(event.at.floor() as i64)),
                ("kind", Out::str(event.kind.name())),
                ("origin", Out::object(origin)),
            ];
            for (key, value, limit) in [
                ("project", &event.project, 80),
                ("computer", &event.computer, 80),
                ("title", &event.title, 120),
                ("detail", &event.detail, 160),
            ] {
                if let Some(value) = value.as_deref().filter(|v| !v.is_empty()) {
                    fields.push((key, Out::str(line(value, limit))));
                }
            }
            if let Some(result) = event.result {
                fields.push(("result", Out::str(result.name())));
            }
            Out::object(fields)
        })
        .collect();
    Out::object(vec![("filter", Out::str(filter.name())), ("events", Out::Array(items)), ("more", Out::Bool(shown.len() > size))])
}

// MARK: - What a record says (the Mac's `JournalText`; the window has the same in `ui/journal.html`)

/// What was done, in the person's language.
pub fn title(event: &Event, s: &crate::i18n::Strings) -> String {
    let name = event.title.as_deref().unwrap_or("");
    let r = event.result;
    match event.kind {
        Kind::TaskStarted if r == Some(Outcome::Failed) => {
            if name.is_empty() { s.t("Задача не запустилась").to_owned() } else { s.format("Задача не запустилась: «%@»", &[name]) }
        }
        Kind::TaskStarted => if name.is_empty() { s.t("Запущена задача").to_owned() } else { s.format("Запущена задача «%@»", &[name]) },
        Kind::TaskFinished => match r {
            Some(Outcome::Succeeded) => s.t("Задача завершена").to_owned(),
            Some(Outcome::Failed) => s.t("Задача завершилась с ошибкой").to_owned(),
            Some(Outcome::TimedOut) => s.t("Задача остановлена по времени").to_owned(),
            _ => s.t("Задача остановлена").to_owned(),
        },
        Kind::TaskStopAsked if r == Some(Outcome::TimedOut) => s.t("Время задачи вышло").to_owned(),
        Kind::TaskStopAsked => s.t("Задачу попросили остановить").to_owned(),
        Kind::TaskQueued => if name.is_empty() { s.t("Задача поставлена в очередь").to_owned() } else { s.format("Задача «%@» поставлена в очередь", &[name]) },
        Kind::BatchStarted => s.format("Запущен пакет «%@»", &[name]),
        Kind::SessionStarted => s.t("Началась сессия").to_owned(),
        Kind::SessionEnded => s.t("Сессия завершена").to_owned(),
        Kind::Other => event.detail.clone().unwrap_or_else(|| s.t("Действие в приложении").to_owned()),
        Kind::AgentAsked => s.t("Агент попросил запустить задачу").to_owned(),
        Kind::AgentDecided => match r {
            Some(Outcome::Allowed) => s.t("Запуск подтверждён").to_owned(),
            Some(Outcome::NotCancelled) => s.format("Никто не отменил за %lld с", &[&crate::agent_tasks::CANCEL_SECONDS.to_string()]),
            _ => s.t("Запуск отклонён").to_owned(),
        },
        Kind::PermissionAsked => if name.is_empty() { s.t("Запрошено разрешение").to_owned() } else { s.format("Запрошено разрешение: %@", &[name]) },
        Kind::PermissionAnswered => match r {
            Some(Outcome::Allowed) => s.t("Разрешено").to_owned(),
            Some(Outcome::Answered) => s.t("Ответ на вопрос").to_owned(),
            _ => s.t("Отклонено").to_owned(),
        },
        Kind::PhonePaired => s.format("Привязан телефон «%@»", &[name]),
        Kind::PhoneUnpaired => s.format("Телефон «%@» отвязан", &[name]),
        Kind::ComputerLinked => s.t("Привязан компьютер").to_owned(),
        Kind::ComputerUnlinked => s.t("Компьютер отвязался").to_owned(),
        Kind::HostKeyTrusted => s.t("Ключ компьютера подтверждён").to_owned(),
        Kind::HooksChanged if r == Some(Outcome::Off) => s.t("Хуки удалены").to_owned(),
        Kind::HooksChanged => s.t("Хуки установлены").to_owned(),
        Kind::SettingsImported => s.t("Настройки импортированы").to_owned(),
        Kind::KeyChanged if r == Some(Outcome::Off) => s.t("Ключ удалён").to_owned(),
        Kind::KeyChanged => s.t("Ключ сохранён").to_owned(),
    }
}

/// Who did it, in a few words.
pub fn origin_text(origin: &Origin, s: &crate::i18n::Strings) -> String {
    match origin.place {
        Place::Mac => s.t("вы, на этом компьютере").to_owned(),
        Place::Agent => s.t("агент").to_owned(),
        Place::Telegram => s.t("вы, из Telegram").to_owned(),
        Place::App => crate::APP_NAME.to_owned(),
        Place::Phone => match origin.name.as_deref() {
            Some(name) => s.format("вы, с «%@»", &[name]),
            None => s.t("вы, с телефона").to_owned(),
        },
    }
}

/// Where: the project and the other computer.
pub fn place(event: &Event) -> Option<String> {
    let parts: Vec<&str> = [event.project.as_deref(), event.computer.as_deref()].into_iter().flatten().collect();
    (!parts.is_empty()).then(|| parts.join(" · "))
}

/// «Сегодня», «Вчера» or the date.
pub fn day(at: chrono::DateTime<chrono::Local>, now: chrono::DateTime<chrono::Local>, s: &crate::i18n::Strings) -> String {
    let date = at.date_naive();
    if date == now.date_naive() {
        s.t("Сегодня").to_owned()
    } else if Some(date) == now.date_naive().pred_opt() {
        s.t("Вчера").to_owned()
    } else {
        s.long_date(&at)
    }
}

fn local(at: f64) -> chrono::DateTime<chrono::Local> {
    use chrono::TimeZone;
    chrono::Local.timestamp_millis_opt((at * 1000.0) as i64).single().unwrap_or_else(chrono::Local::now)
}

/// Telegram's `/journal` (the Mac's `BotScreens.journal`): the last `count` records, newest first, under their day — the
/// time, what was done, where and who. Older ones are left out when the message would pass `limit` characters.
pub fn telegram_html(events: &[Event], count: usize, now: chrono::DateTime<chrono::Local>, limit: usize, s: &crate::i18n::Strings) -> String {
    use crate::telegram::escape;
    let last: Vec<&Event> = events.iter().rev().take(count).collect();
    if last.is_empty() {
        return format!("📓 {}", escape(s.t("В «Журнале» пока пусто.")));
    }
    let mut lines = vec![format!("📓 <b>{}</b>", escape(s.t("Журнал")))];
    let mut length = lines[0].chars().count();
    let mut shown_day: Option<String> = None;
    for event in last {
        let at = local(event.at);
        let today = day(at, now, s);
        let mut block = Vec::new();
        if shown_day.as_deref() != Some(today.as_str()) {
            block.push(String::new());
            block.push(format!("<i>{}</i>", escape(&today)));
        }
        let mut line = format!("{} {}", at.format("%H:%M"), title(event, s));
        if let Some(place) = place(event) {
            line += &format!(" — {place}");
        }
        line += &format!(" · {}", origin_text(&event.origin, s));
        block.push(escape(&line));
        let added: usize = block.iter().map(|l| l.chars().count() + 1).sum();
        if length + added > limit {
            break;
        }
        length += added;
        lines.extend(block);
        shown_day = Some(today);
    }
    lines.join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scratch(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("aihubbar-journal-{name}-{}", crate::runs::new_id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn event(at: f64, kind: Kind, keys: &[&str]) -> Event {
        let mut entry = Entry::new();
        for key in keys {
            entry = entry.key(*key);
        }
        make(kind, Origin::HERE, entry, at)
    }

    #[test]
    fn a_record_is_the_macs_line_and_reads_back() {
        let dir = scratch("line");
        let written = make(
            Kind::PermissionAnswered,
            Origin::phone("iPhone\u{202e} Олега\nсо второй строкой"),
            Entry::new().key("ask:1").key("ask:1").title("Bash").detail("x".repeat(400)).result(Outcome::Allowed),
            1_796_600_000.5,
        );
        append(&written, &dir).unwrap();
        let text = std::fs::read_to_string(dir.join(FILE_NAME)).unwrap();
        assert!(text.ends_with('\n') && text.lines().count() == 1);
        let value: serde_json::Value = serde_json::from_str(text.trim()).unwrap();
        assert_eq!(value["kind"], "permissionAnswered");
        assert_eq!(value["result"], "allowed");
        assert_eq!(value["origin"]["place"], "phone");
        assert_eq!(value["origin"]["name"], "iPhone Олега со второй строкой");
        assert_eq!(value["keys"], serde_json::json!(["ask:1"]));
        assert!(value.get("project").is_none(), "nothing written for a field that is empty");
        assert!(value["detail"].as_str().unwrap().ends_with(" […]"));
        // A line the Mac wrote reads here, and one of a newer kind is skipped.
        let mac = r#"{"at":1796600001.25,"computer":"MacBook Air","id":"a","keys":["s:r"],"kind":"taskStarted","origin":{"place":"agent"},"title":"Обновить"}"#;
        let newer = r#"{"at":1796600002,"id":"b","keys":[],"kind":"somethingNew","origin":{"place":"mac"}}"#;
        std::fs::write(dir.join(FILE_NAME), format!("{text}{mac}\n{newer}\n{{torn")).unwrap();
        let read = load(&dir);
        assert_eq!(read.len(), 2);
        assert_eq!(read[1].kind, Kind::TaskStarted);
        assert_eq!(read[1].computer.as_deref(), Some("MacBook Air"));
        assert_eq!(read[0], written);
    }

    #[test]
    fn telegram_shows_the_last_records_newest_first_under_their_day() {
        use chrono::TimeZone;
        let s = crate::i18n::Strings::default();
        let now = chrono::Local.with_ymd_and_hms(2026, 12, 7, 18, 0, 0).unwrap();
        let at = |day: u32, hour: u32| chrono::Local.with_ymd_and_hms(2026, 12, day, hour, 5, 0).unwrap().timestamp() as f64;
        assert_eq!(telegram_html(&[], 15, now, 3800, &s), "📓 В «Журнале» пока пусто.");
        let events = vec![
            make(Kind::PhonePaired, Origin::HERE, Entry::new().title("iPhone"), at(5, 9)),
            make(Kind::TaskStarted, Origin::TELEGRAM, Entry::new().title("Fix <cart>").project("shop").computer(Some("Mac mini")), at(6, 10)),
            make(Kind::PermissionAnswered, Origin::phone("iPhone"), Entry::new().result(Outcome::Allowed), at(7, 11)),
        ];
        let html = telegram_html(&events, 2, now, 3800, &s);
        assert_eq!(
            html,
            "📓 <b>Журнал</b>

<i>Сегодня</i>
11:05 Разрешено · вы, с «iPhone»

<i>Вчера</i>
10:05 Запущена задача «Fix &lt;cart&gt;» — shop · Mac mini · вы, из Telegram"
        );
        // Past the limit the older ones are left out, a day's heading with them.
        assert_eq!(telegram_html(&events, 3, now, 70, &s), "📓 <b>Журнал</b>

<i>Сегодня</i>
11:05 Разрешено · вы, с «iPhone»");
    }

    #[test]
    fn work_done_for_someone_carries_its_origin_and_thread() {
        let inside = with(Origin::phone("iPad"), &["queue:7".to_owned()], || {
            assert_eq!(current_origin().place, Place::Phone);
            with(Origin::APP, &[], || record(Kind::TaskStarted, Entry::new().key("s:r")))
        });
        assert_eq!(inside.origin, Origin::APP);
        assert_eq!(inside.keys, ["s:r", "queue:7"]);
        assert_eq!(current_origin(), Origin::HERE);
        let said = with(Origin::TELEGRAM, &[], || record(Kind::PermissionAnswered, Entry::new().by(Origin::AGENT)));
        assert_eq!(said.origin, Origin::AGENT);
        assert!(record(Kind::Other, Entry::new()).keys.is_empty());
        assert_eq!(Entry::new().folder(r"C:\Users\x\site\\").project.as_deref(), Some("site"));
        assert_eq!(Entry::new().folder("/home/x/app").project.as_deref(), Some("app"));
    }

    #[test]
    fn the_file_turns_over_past_its_size() {
        let dir = scratch("size");
        std::fs::write(dir.join(FILE_NAME), vec![b' '; MAX_FILE_SIZE as usize + 1]).unwrap();
        std::fs::write(dir.join(OLDER_NAME), b"old").unwrap();
        append(&event(1.0, Kind::Other, &[]), &dir).unwrap();
        assert_eq!(std::fs::metadata(dir.join(OLDER_NAME)).unwrap().len(), MAX_FILE_SIZE + 1);
        assert_eq!(load(&dir).len(), 1);
        clear(&dir);
        assert!(load(&dir).is_empty());
    }

    #[test]
    fn a_request_counts_once_and_a_tasks_session_is_told_as_the_task() {
        let dir = scratch("once");
        for e in [
            event(1.0, Kind::PermissionAsked, &["ask:1", "s:a"]),
            event(2.0, Kind::PermissionAsked, &["ask:1", "s:a"]),
            event(3.0, Kind::SessionStarted, &["s:run"]),
            event(4.0, Kind::TaskStarted, &["s:run"]),
            event(5.0, Kind::SessionStarted, &["s:other"]),
        ] {
            append(&e, &dir).unwrap();
        }
        let kinds: Vec<Kind> = load(&dir).iter().map(|e| e.kind).collect();
        assert_eq!(kinds, [Kind::PermissionAsked, Kind::TaskStarted, Kind::SessionStarted]);
    }

    #[test]
    fn a_thread_follows_shared_keys_and_decisions_go_beside_their_step() {
        let events = vec![
            event(1.0, Kind::AgentAsked, &["agent:1"]),
            event(2.0, Kind::AgentDecided, &["agent:1"]),
            event(3.0, Kind::TaskStarted, &["agent:1", "s:r"]),
            event(4.0, Kind::PermissionAsked, &["ask:9", "s:r"]),
            event(5.0, Kind::PermissionAnswered, &["ask:9", "s:r"]),
            event(6.0, Kind::PhonePaired, &[]),
            event(7.0, Kind::TaskFinished, &["s:r"]),
        ];
        let thread = thread(&events[6], &events);
        assert_eq!(thread.len(), 6);
        let steps = steps(&thread);
        let shape: Vec<(Kind, usize)> = steps.iter().map(|s| (s.event.kind, s.decisions.len())).collect();
        assert_eq!(shape, [(Kind::AgentAsked, 1), (Kind::TaskStarted, 0), (Kind::PermissionAsked, 1), (Kind::TaskFinished, 0)]);
        assert_eq!(super::thread(&events[5], &events).len(), 1, "a record with no keys is its own story");
        // A decision whose step was cut off stands alone.
        let lone = super::thread(&events[1], &events[1..2]);
        assert_eq!(super::steps(&lone).len(), 1);
    }

    #[test]
    fn the_phones_page_is_newest_first_filtered_and_continues_after_an_id() {
        let events: Vec<Event> = (0..7)
            .map(|i| event(f64::from(i) + 0.9, if i % 2 == 0 { Kind::TaskStarted } else { Kind::PhonePaired }, &[]))
            .collect();
        let json = |out: crate::mobile::encoding::Out| serde_json::from_str::<serde_json::Value>(&out.text()).unwrap();
        let first = json(page(&events, None, Filter::All, 3));
        let ids: Vec<&str> = first["events"].as_array().unwrap().iter().map(|e| e["id"].as_str().unwrap()).collect();
        assert_eq!(ids, [events[6].id.as_str(), events[5].id.as_str(), events[4].id.as_str()]);
        assert_eq!(first["more"], true);
        assert_eq!(first["events"][0]["at"], 6);
        let next = json(page(&events, Some(&events[4].id), Filter::Tasks, 3));
        let ids: Vec<&str> = next["events"].as_array().unwrap().iter().map(|e| e["id"].as_str().unwrap()).collect();
        assert_eq!(ids, [events[2].id.as_str(), events[0].id.as_str()]);
        assert_eq!(next["more"], false);
        assert_eq!(next["filter"], "tasks");
        assert_eq!(page(&events, Some("nobody"), Filter::All, 3).text(), r#"{"filter":"all","events":[],"more":false}"#);
        assert!(page(&events, None, Filter::All, 1).text().starts_with(&format!(r#"{{"filter":"all","events":[{{"id":"{}","at":6,"kind":"taskStarted","origin":{{"place":"mac"}}}}]"#, events[6].id)));
        assert!(Filter::Access.takes(Kind::PhonePaired) && !Filter::Access.takes(Kind::Other) && !Filter::Access.takes(Kind::TaskQueued));
    }
}
