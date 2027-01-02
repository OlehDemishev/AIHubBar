//! What the phone sees of this computer (SPEC-mobile «Hub → phone»; the Mac's `MobileAppState.swift`, its static
//! part): the state's collections built from the app's data, patches of what changed, and the answers to commands.

use chrono::{DateTime, Utc};

use super::encoding::{hex, Out};
use super::sodium;
use crate::approvals::{Question, Request};
use crate::limit_history::{self, LimitHistory};
use crate::runs::Run;
use crate::sessions::{Session, State};

/// One collection's items: id → the item's JSON.
pub type Collection = Vec<(String, Out)>;

pub const COLLECTION_NAMES: [&str; 6] = ["computers", "sessions", "requests", "runs", "limits", "hub"];

/// A project's key on the wire: a short hash of its folder, the same on every start.
pub fn project_key(path: &str) -> String {
    hex(&sodium::hash(8, path.as_bytes(), None))
}

/// The protocol's agent for a session's `agent` (the hook's name for it; none is Claude Code).
pub fn agent(name: Option<&str>) -> &'static str {
    match name.unwrap_or("claude") {
        n if n.contains("codex") => "codex",
        n if n.contains("copilot") => "copilot",
        n if n.contains("gemini") => "gemini",
        n if n.contains("cursor") => "cursor",
        n if n.contains("claude") => "claude",
        _ => "other",
    }
}

pub fn seconds(date: DateTime<Utc>) -> Out {
    Out::Integer(date.timestamp())
}

fn optional(text: Option<String>) -> Out {
    text.map(Out::String).unwrap_or(Out::Null)
}

fn prefix(text: &str, limit: usize) -> String {
    text.chars().take(limit).collect()
}

/// At most `limit` characters, one line.
pub fn cut(text: &str, limit: usize) -> String {
    let line = text.lines().collect::<Vec<_>>().join(" ");
    if line.chars().count() > limit { format!("{}…", prefix(&line, limit)) } else { line }
}

/// One decimal, as the phone shows it.
fn tenth(value: f64) -> Out {
    Out::Number((value * 10.0).round() / 10.0)
}

/// One session row; `log_rev` only for a conversation this computer can read (`session.log`).
/// `writable` only on a session the hub runs itself, `inbox` on one open elsewhere that takes a message (`session.send`
/// goes into both); `resumable` on a closed one that
/// `session.resume` goes on with there.
#[allow(clippy::too_many_arguments)]
pub fn session(session: &Session, state: State, context: Option<f64>, computer: &str, log_rev: Option<i64>, writable: bool, inbox: bool, resumable: bool) -> Out {
    let state = match state {
        State::Running | State::Unknown => "running",
        State::Waiting => "waiting",
        State::Done => "done",
        State::Ended => "ended",
        State::Error => "error",
    };
    let doing = session.last_tool.as_ref().map(|tool| {
        let target = session.last_target.as_deref().map(|t| t.rsplit(['/', '\\']).next().unwrap_or(t).to_owned());
        [Some(tool.clone()), target].into_iter().flatten().collect::<Vec<_>>().join(" ")
    });
    let mut row = Out::object(vec![
        ("id", Out::str(&session.id)),
        ("computer", Out::str(computer)),
        ("agent", Out::str(agent(session.agent.as_deref()))),
        ("project", Out::str(prefix(&session.display_project(), 128))),
        ("worktree", optional(session.worktree_name().map(|w| prefix(&w, 128)))),
        ("state", Out::str(state)),
        ("task", optional(session.task.as_deref().map(|t| cut(t, 200)))),
        ("doing", optional(doing.map(|d| cut(&d, 200)))),
        ("context_percent", context.map(|part| tenth(part * 100.0)).unwrap_or(Out::Null)),
        ("started_at", session.started_at.map(seconds).unwrap_or(Out::Null)),
        ("updated_at", seconds(session.updated_at)),
    ]);
    if let (Some(rev), Out::Object(fields)) = (log_rev, &mut row) {
        fields.push(("log_rev".to_owned(), Out::Integer(rev)));
    }
    if let (true, Out::Object(fields)) = (writable, &mut row) {
        fields.push(("writable".to_owned(), Out::Bool(true)));
    } else if let (true, Out::Object(fields)) = (inbox, &mut row) {
        fields.push(("inbox".to_owned(), Out::Bool(true)));
    } else if let (true, Out::Object(fields)) = (resumable, &mut row) {
        fields.push(("resumable".to_owned(), Out::Bool(true)));
    }
    if let (Some(title), Out::Object(fields)) = (&session.title, &mut row) {
        fields.push(("title".to_owned(), Out::str(prefix(title, crate::session_marks::TITLE_LIMIT))));
    }
    if let (true, Out::Object(fields)) = (session.pinned, &mut row) {
        fields.push(("pinned".to_owned(), Out::Bool(true)));
    }
    row
}

/// `sessions.archived`'s answer: this computer's hidden sessions, newest first, at most 100.
pub fn archived(mut hidden: Vec<(Session, State)>) -> Out {
    hidden.sort_by_key(|(session, _)| std::cmp::Reverse(session.updated_at));
    let rows = hidden.iter().take(100).map(|(session, _)| {
        Out::object(vec![
            ("id", Out::str(&session.id)),
            ("agent", Out::str(session.agent.as_deref().unwrap_or("claude"))),
            ("project", Out::str(prefix(&session.display_project(), 128))),
            ("task", optional(session.task.as_deref().map(|t| cut(t, 200)))),
            ("title", optional(session.title.as_deref().map(|t| prefix(t, crate::session_marks::TITLE_LIMIT)))),
            ("updated_at", seconds(session.updated_at)),
        ])
    });
    Out::object(vec![("sessions", Out::Array(rows.collect()))])
}

pub fn request(request: &Request, agent: &str, computer: &str, wait_seconds: i64) -> Out {
    let created = request.created.floor() as i64;
    let mut row = Out::object(vec![
        ("id", Out::str(&request.id)),
        ("session", Out::str(&request.session_id)),
        ("computer", Out::str(computer)),
        ("agent", Out::str(agent)),
        ("project", optional(request.project.as_deref().map(|p| prefix(p, 128)))),
        ("tool", Out::str(prefix(if request.tool.is_empty() { "?" } else { &request.tool }, 64))),
        ("summary", Out::str(cut(&request.summary, 200))),
        ("created_at", Out::Integer(created)),
        ("expires_at", Out::Integer(created + wait_seconds)),
    ]);
    if let (Out::Object(fields), Some(asked)) = (&mut row, request.questions.as_deref()) {
        fields.push(("questions".into(), questions(asked)));
    }
    row
}

/// A question with options on the wire (AIHubBar-mobile protocol, «A question with options»), already cut to its
/// limits on reading (`Question::fitted`).
pub fn questions(questions: &[Question]) -> Out {
    Out::Array(
        questions
            .iter()
            .map(|q| {
                let mut fields = vec![("question", Out::str(&q.question))];
                if let Some(header) = &q.header {
                    fields.push(("header", Out::str(header)));
                }
                fields.push(("multi", Out::Bool(q.multi)));
                let options = q
                    .options
                    .iter()
                    .map(|o| {
                        let mut fields = vec![("label", Out::str(&o.label))];
                        if let Some(description) = &o.description {
                            fields.push(("description", Out::str(description)));
                        }
                        Out::object(fields)
                    })
                    .collect();
                fields.push(("options", Out::Array(options)));
                Out::object(fields)
            })
            .collect(),
    )
}

pub fn run(run: &Run, computer: &str, cost: Option<f64>) -> Out {
    let pr = run.pull_request_url.clone().filter(|url| url.starts_with("https://") && url.len() <= 500);
    let state = serde_json::to_value(run.state).ok().and_then(|v| v.as_str().map(str::to_owned)).unwrap_or_else(|| "running".into());
    Out::object(vec![
        ("id", Out::str(&run.id)),
        ("computer", Out::str(computer)),
        ("agent", Out::str(if run.is_codex() { "codex" } else { "claude" })),
        ("project", Out::str(prefix(&run.project, 128))),
        ("title", optional((!run.command_title.is_empty()).then(|| prefix(&run.command_title, 128)))),
        ("task", Out::str(cut(&run.task, 200))),
        ("state", Out::str(state)),
        ("paused_by_limit", Out::Bool(run.is_paused())),
        ("started_at", seconds(run.started_at)),
        ("finished_at", run.finished_at.map(seconds).unwrap_or(Out::Null)),
        ("summary", optional(run.summary.as_deref().map(|s| cut(s, 200)))),
        ("branch", optional(run.worktree_branch.as_deref().map(|b| prefix(b, 200)))),
        ("branch_pending", Out::Bool(false)),
        ("pr", optional(pr)),
        ("tokens", run.usage.as_ref().map(|u| Out::Integer(u.tokens() as i64)).unwrap_or(Out::Null)),
        ("cost_usd", cost.map(|c| Out::Number((c * 100.0).round() / 100.0)).unwrap_or(Out::Null)),
    ])
}

/// Another computer's background task, as its helper reports it.
pub fn remote_run(run: &crate::remote::RemoteRun, computer: &str, now: DateTime<Utc>) -> Out {
    use crate::remote::RunState as Remote;
    let state = match run.state {
        Remote::Running => "running",
        Remote::Succeeded => "succeeded",
        Remote::Failed => "failed",
        Remote::Stopped => "stopped",
    };
    let at = |seconds: f64| Out::Integer(seconds.floor() as i64);
    Out::object(vec![
        ("id", Out::str(&run.id)),
        ("computer", Out::str(computer)),
        ("agent", Out::str("claude")),
        ("project", Out::str(prefix(&run.project(), 128))),
        ("title", Out::Null),
        ("task", Out::str(cut(run.task.as_deref().unwrap_or(""), 200))),
        ("state", Out::str(state)),
        ("paused_by_limit", Out::Bool(false)),
        ("started_at", run.started.or(run.finished).map(at).unwrap_or_else(|| seconds(now))),
        ("finished_at", run.finished.map(at).unwrap_or(Out::Null)),
        ("summary", optional(run.summary.as_deref().map(|s| cut(s, 200)))),
        ("branch", optional(if run.tidied { None } else { run.branch.as_deref().map(|b| prefix(b, 200)) })),
        ("branch_pending", Out::Bool(run.pending && !run.tidied)),
        ("pr", Out::Null),
        ("tokens", Out::Null),
        ("cost_usd", run.cost.map(|c| Out::Number((c.max(0.0) * 100.0).round() / 100.0)).unwrap_or(Out::Null)),
    ])
}

/// `economics`: the last 30 days of Claude Code tokens (priced with the Anthropic API price from Settings, as the
/// limits' history does; without one, no days) and the 20 models cheapest for the task, released in the last year, as
/// «Экономика AI» shows them. `size`: `question`, `task` or `feature`.
pub fn economics(size: &str, days: &[crate::token_usage::UsageDay], price: Option<(f64, f64)>, models: &[crate::economics::ModelPrice], speeds: &std::collections::HashMap<String, crate::economics::ModelSpeed>, read_at: Option<DateTime<Utc>>, now: DateTime<Utc>) -> Out {
    use crate::economics::{rows, TaskSize, TaskTokens};
    let task_size = match size {
        "question" => TaskSize::Question,
        "feature" => TaskSize::Large,
        _ => TaskSize::Task,
    };
    let mut recent = crate::token_usage::recent(days, 30, now);
    recent.sort_by(|a, b| a.day.cmp(&b.day));
    let day_items = price
        .map(|price| {
            recent
                .iter()
                .map(|day| {
                    Out::object(vec![
                        ("day", Out::str(&day.day)),
                        ("model", Out::str("claude-code")),
                        ("tokens", Out::Integer(day.tokens() as i64)),
                        ("cost_usd", Out::Number((day.cost(price) * 100.0).round() / 100.0)),
                    ])
                })
                .collect()
        })
        .unwrap_or_default();
    let since = (now - chrono::Duration::days(365)).format("%Y-%m-%d").to_string();
    let mut found = rows(models, task_size, &TaskTokens::of(&recent), None, "", Some(&since), speeds);
    found.sort_by(|a, b| a.task_cost.total_cmp(&b.task_cost));
    let model_items = found
        .iter()
        .take(20)
        .map(|row| {
            Out::object(vec![
                ("id", Out::str(prefix(&row.price.id(), 200))),
                ("name", Out::str(prefix(&row.price.name, 128))),
                ("provider", Out::str(prefix(&row.price.provider, 64))),
                // A question costs fractions of a cent, a month hundreds of dollars.
                ("task_cost_usd", Out::Number((row.task_cost.max(0.0) * 100_000.0).round() / 100_000.0)),
                ("month_cost_usd", Out::Number((row.month_cost.max(0.0) * 100.0).round() / 100.0)),
                ("task_seconds", row.task_seconds.filter(|s| s.is_finite()).map(|s| Out::Number(s.round())).unwrap_or(Out::Null)),
            ])
        })
        .collect();
    Out::object(vec![
        ("size", Out::str(size)),
        ("days", Out::Array(day_items)),
        ("models", Out::Array(model_items)),
        ("read_at", read_at.map(seconds).unwrap_or(Out::Null)),
    ])
}

pub struct Limit<'a> {
    pub id: &'a str,
    pub service: &'a str,
    pub window: &'a str,
    pub title: &'a str,
    pub percent: Option<f64>,
    pub resets_at: Option<DateTime<Utc>>,
    pub runs_out_at: Option<DateTime<Utc>>,
    pub read_at: Option<DateTime<Utc>>,
    pub error: Option<&'a str>,
}

pub fn limit(limit: &Limit) -> Out {
    Out::object(vec![
        ("id", Out::str(limit.id)),
        ("service", Out::str(prefix(limit.service, 64))),
        ("window", Out::str(prefix(limit.window, 64))),
        ("title", Out::str(prefix(limit.title, 128))),
        ("used_percent", limit.percent.map(|p| tenth(p.clamp(0.0, 150.0))).unwrap_or(Out::Null)),
        ("resets_at", limit.resets_at.map(seconds).unwrap_or(Out::Null)),
        ("runs_out_at", limit.runs_out_at.map(seconds).unwrap_or(Out::Null)),
        ("read_at", limit.read_at.map(seconds).unwrap_or(Out::Null)),
        ("stale", Out::Bool(false)),
        ("error", optional(limit.error.map(|e| cut(e, 200)))),
    ])
}

/// Free space in steps of 100 MB: the exact count moves all the time. `keep_awake`: whether «Не спать» holds this
/// computer awake now (the Mac's `hub.keep_awake`, #897).
pub fn hub(keep_awake: Option<bool>, free_bytes: Option<u64>, tasks_allowed: bool) -> Out {
    Out::object(vec![
        ("id", Out::str("hub")),
        ("keep_awake", keep_awake.map(Out::Bool).unwrap_or(Out::Null)),
        ("free_bytes", free_bytes.map(|b| Out::Integer((b / 100_000_000 * 100_000_000) as i64)).unwrap_or(Out::Null)),
        ("tasks_allowed", Out::Bool(tasks_allowed)),
    ])
}

/// One id per computer on the phone (SPEC-mobile «Computers»): another computer goes by the id its helper reports —
/// its own AI Hub Bar's `computer`, or one the helper keeps — so a computer paired directly and the same one seen through
/// this hub are one computer. One whose helper is older and reports none (or reports an id already taken here: this
/// computer's own, another one's) stays under its id from Settings.
#[derive(Debug, Default)]
pub struct ComputerIds {
    by_machine: Vec<(String, String)>,
}

impl ComputerIds {
    /// `machines`: the other computers' ids from Settings; `reported`: (machine id, computer id) as their helpers last
    /// said.
    pub fn new(hub: &str, machines: &[String], reported: &std::collections::BTreeMap<String, String>) -> ComputerIds {
        let mut taken = vec![hub.to_owned()];
        let mut by_machine = Vec::new();
        for machine in machines {
            let others = machines.iter().any(|other| other != machine && Some(other) == reported.get(machine));
            let id = reported.get(machine).filter(|id| !taken.contains(id) && !others).cloned().unwrap_or_else(|| machine.clone());
            taken.push(id.clone());
            by_machine.push((machine.clone(), id));
        }
        ComputerIds { by_machine }
    }

    /// The id the phone knows a computer by.
    pub fn computer(&self, machine: &str) -> String {
        self.by_machine.iter().find(|(m, _)| m == machine).map(|(_, id)| id.clone()).unwrap_or_else(|| machine.to_owned())
    }

    /// The computer (its id from Settings) a computer id from the phone points at; its Settings id too, from a phone
    /// that still has the state from before its helper reported an id.
    pub fn machine(&self, computer: &str) -> Option<String> {
        self.by_machine
            .iter()
            .find(|(_, id)| id == computer)
            .or_else(|| self.by_machine.iter().find(|(m, _)| m == computer))
            .map(|(m, _)| m.clone())
    }
}

// Patches

fn collection<'a>(all: &'a [(&'static str, Collection)], name: &str) -> &'a [(String, Out)] {
    all.iter().find(|(n, _)| *n == name).map(|(_, c)| c.as_slice()).unwrap_or(&[])
}

pub type Collections = Vec<(&'static str, Collection)>;

/// The ops that turn `old` into `new`, collection by collection: changed or new items `put`, gone ones `del`.
pub fn diff(old: &Collections, new: &Collections) -> Vec<Out> {
    let mut ops = Vec::new();
    for name in COLLECTION_NAMES {
        let before: Vec<(&str, String)> = collection(old, name).iter().map(|(id, v)| (id.as_str(), v.text())).collect();
        let after = collection(new, name);
        for (id, value) in after {
            if before.iter().find(|(b, _)| b == id).map(|(_, text)| text) != Some(&value.text()) {
                ops.push(Out::object(vec![("op", Out::str("put")), ("c", Out::str(name)), ("v", value.clone())]));
            }
        }
        let mut gone: Vec<&str> = before.iter().map(|(id, _)| *id).filter(|id| !after.iter().any(|(a, _)| a == id)).collect();
        gone.sort_unstable();
        gone.dedup();
        for id in gone {
            ops.push(Out::object(vec![("op", Out::str("del")), ("c", Out::str(name)), ("id", Out::str(id))]));
        }
    }
    ops
}

pub fn state_body(rev: i64, collections: &Collections) -> Out {
    Out::object(vec![
        ("rev", Out::Integer(rev)),
        (
            "c",
            Out::Object(COLLECTION_NAMES.iter().map(|name| (name.to_string(), Out::Array(collection(collections, name).iter().map(|(_, v)| v.clone()).collect()))).collect()),
        ),
    ])
}

/// The state and patches the phones were sent: one numbering for every phone.
#[derive(Default)]
pub struct Sent {
    rev: i64,
    collections: Collections,
}

impl Sent {
    /// Whether a state went out yet: patches only follow one.
    pub fn has_state(&self) -> bool {
        !self.collections.is_empty()
    }

    /// The `state` body for `now`, a new revision when it changed.
    pub fn state(&mut self, now: Collections) -> Out {
        if self.collections.is_empty() || !diff(&self.collections, &now).is_empty() {
            self.rev += 1;
            self.collections = now;
        }
        state_body(self.rev, &self.collections)
    }

    /// A `patch` body when something changed since the last state or patch; None otherwise (or before any state).
    pub fn patch(&mut self, now: Collections) -> Option<Out> {
        if self.collections.is_empty() {
            return None;
        }
        let ops = diff(&self.collections, &now);
        if ops.is_empty() {
            return None;
        }
        let base = self.rev;
        self.rev += 1;
        self.collections = now;
        Some(Out::object(vec![("rev", Out::Integer(self.rev)), ("base", Out::Integer(base)), ("ops", Out::Array(ops.into_iter().take(2000).collect()))]))
    }
}

pub fn reply(ok: bool, error: Option<&str>, text: Option<&str>, id: Option<&str>) -> Out {
    let mut fields = vec![("ok", Out::Bool(ok))];
    if let Some(code) = error {
        let mut details = vec![("code", Out::str(code))];
        if let Some(text) = text {
            details.push(("text", Out::str(prefix(text, 500))));
        }
        fields.push(("error", Out::object(details)));
    }
    if let Some(id) = id {
        fields.push(("id", Out::str(id)));
    }
    Out::object(fields)
}

/// A question instead of a start (`limit`, `busy_folder`): the phone answers it by sending the task again with its
/// choice (`when_limit`, `worktree`).
pub fn question(kind: &str, text: &str) -> Out {
    Out::object(vec![
        ("ok", Out::Bool(false)),
        ("error", Out::Null),
        ("question", Out::object(vec![("kind", Out::str(kind)), ("text", Out::str(prefix(if text.is_empty() { "?" } else { text }, 500)))])),
    ])
}

/// `run.log`'s answer: the log's entries after `after`, at most 200, each cut to 400 characters. Kinds: `text`,
/// `tool`, `result`, `error`.
pub fn run_log(id: &str, entries: &[(&str, String)], after: usize) -> Out {
    let start = after.min(entries.len());
    let page: Vec<&(&str, String)> = entries[start..].iter().take(200).collect();
    let lines = page.iter().map(|(kind, text)| Out::object(vec![("kind", Out::str(*kind)), ("text", Out::str(prefix(text, 400)))])).collect();
    Out::object(vec![
        ("id", Out::str(id)),
        ("after", Out::Integer(start as i64)),
        ("lines", Out::Array(lines)),
        ("more", Out::Bool(start + page.len() < entries.len())),
    ])
}

const HISTORY_WINDOWS: usize = 12;
/// All the windows' points together: at some 36 bytes each the answer stays well under a frame's 60 KB.
const HISTORY_TOTAL: usize = 1_300;

/// `limits.history`'s answer (the Mac's `Mobile.limitsHistory`): the readings kept of a service's windows. A service this
/// computer doesn't read has empty lists; notes and tokens per project are not read here.
pub fn limits_history(service: &str, limit: Option<&crate::hub::Limit>, history: &LimitHistory, now: DateTime<Utc>) -> Out {
    let shown: Vec<_> = limit.iter().flat_map(|limit| limit.windows.iter().take(HISTORY_WINDOWS).map(|window| (window, history.of(&limit_history::key(limit.source, &window.title))))).collect();
    let mut step = limit_history::STEP;
    let points = loop {
        let points: Vec<_> = shown.iter().map(|(_, readings)| limit_history::thinned(readings, step, now)).collect();
        if points.iter().map(Vec::len).sum::<usize>() <= HISTORY_TOTAL {
            break points;
        }
        step = step * 2;
    };
    let windows = shown.iter().zip(points).enumerate().map(|(index, ((window, _), points))| {
        let points = points.into_iter().map(|p| Out::object(vec![("at", seconds(p.at)), ("percent", Out::Number((p.percent.clamp(0.0, 150.0) * 10.0).round() / 10.0))]));
        Out::object(vec![("window", Out::str(index.to_string())), ("title", Out::str(prefix(&window.title, 128))), ("points", Out::Array(points.collect()))])
    });
    Out::object(vec![
        ("service", Out::str(service)),
        ("windows", Out::Array(windows.collect())),
        ("notes", Out::Array(Vec::new())),
        ("projects", Out::Array(Vec::new())),
    ])
}

/// The most lines in a `session.log` page, and the most bytes they take, so the frame stays under 60 KB.
pub const LOG_PAGE_LINES: usize = 500;
pub const LOG_PAGE_BYTES: usize = 56_000;

/// `session.log`'s answer, as the Mac's `Mobile.sessionLog`: with `after` the lines newer than it, oldest first; else the
/// page that ends before `before` (or at the end). Lines are numbered by their place, so `n` is an index.
pub fn session_log(session: &str, lines: &[crate::transcript::Line], rev: i64, before: Option<i64>, after: Option<i64>) -> Out {
    fn line(line: &crate::transcript::Line) -> Out {
        let mut fields = vec![("n", Out::Integer(line.n as i64)), ("kind", Out::str(line.kind.as_str()))];
        if let Some(at) = line.at {
            fields.push(("at", seconds(at)));
        }
        fields.push(("text", Out::str(&line.text)));
        if let Some(tool) = &line.tool {
            fields.push(("tool", Out::str(prefix(tool, 64))));
        }
        if line.cont {
            fields.push(("cont", Out::Bool(true)));
        }
        if line.hub {
            fields.push(("via", Out::str("hub")));
        }
        if let Some(of) = line.of {
            fields.push(("of", Out::Integer(of as i64)));
        }
        Out::object(fields)
    }
    let mut page: Vec<Out> = Vec::new();
    let mut bytes = 0;
    let mut fits = |page: &Vec<Out>, value: &Out| {
        let size = value.bytes().len() + 1;
        if !page.is_empty() && (page.len() >= LOG_PAGE_LINES || bytes + size > LOG_PAGE_BYTES) {
            return false;
        }
        bytes += size;
        true
    };
    let count = lines.len() as i64;
    let more = if let Some(after) = after {
        let mut index = (after.min(count - 1) + 1).max(0) as usize;
        while index < lines.len() {
            let value = line(&lines[index]);
            if !fits(&page, &value) {
                break;
            }
            page.push(value);
            index += 1;
        }
        index < lines.len()
    } else {
        let mut index = before.unwrap_or(count).clamp(0, count) as usize;
        while index > 0 {
            let value = line(&lines[index - 1]);
            if !fits(&page, &value) {
                break;
            }
            page.push(value);
            index -= 1;
        }
        page.reverse();
        index > 0
    };
    Out::object(vec![("session", Out::str(session)), ("lines", Out::Array(page)), ("more", Out::Bool(more)), ("rev", Out::Integer(rev))])
}

#[cfg(test)]
mod tests {
    use super::*;

    /// As the Mac's `limitsHistory` test: one reading for each half an hour, an unknown service has empty lists.
    #[test]
    fn a_services_history() {
        use crate::hub::{Limit, Source, Window};
        let now = DateTime::from_timestamp(1_764_420_000, 0).unwrap();
        let window = |title: &str, percent: f64| Window { title: title.into(), percent: Some(percent), detail: None, resets_at: None, runs_out_at: None };
        let mut history = LimitHistory::default();
        for (ago, percent) in [(9 * 86_400, 90.0), (7200, 10.0), (4200, 20.0), (3600, 25.55), (60, 3.0)] {
            history.record("codex|неделя", percent, None, now - chrono::Duration::seconds(ago));
        }
        let limit = Limit { source: Source::Codex, windows: vec![window("неделя", 3.0), window("5 ч", 0.0)], error: None };
        let text = limits_history("codex", Some(&limit), &history, now).text();
        assert_eq!(text, r#"{"service":"codex","windows":[{"window":"0","title":"неделя","points":[{"at":1764412800,"percent":10},{"at":1764416400,"percent":25.6},{"at":1764419940,"percent":3}]},{"window":"1","title":"5 ч","points":[]}],"notes":[],"projects":[]}"#);
        assert_eq!(limits_history("mistral", None, &history, now).text(), r#"{"service":"mistral","windows":[],"notes":[],"projects":[]}"#);
    }

    /// Twelve full windows still go in one frame (60 KB).
    #[test]
    fn a_full_history_fits_a_frame() {
        use crate::hub::{Limit, Source, Window};
        let now = DateTime::from_timestamp(1_764_420_000, 0).unwrap();
        let windows: Vec<Window> = (0..12).map(|i| Window { title: format!("Окно {i}"), percent: Some(1.0), detail: None, resets_at: None, runs_out_at: None }).collect();
        let mut history = LimitHistory::default();
        for step in (0..384).rev() {
            for window in &windows {
                history.record(&limit_history::key(Source::Codex, &window.title), f64::from(step % 90) + 0.5, None, now - chrono::Duration::minutes(i64::from(step) * 30));
            }
        }
        let bytes = limits_history("codex", Some(&Limit { source: Source::Codex, windows, error: None }), &history, now).text().len();
        assert!((15_000..56_000).contains(&bytes), "{bytes}");
    }

    fn item(id: &str, value: i64) -> (String, Out) {
        (id.to_owned(), Out::object(vec![("id", Out::str(id)), ("n", Out::Integer(value))]))
    }

    fn transcript_lines(count: usize, text: &str) -> Vec<crate::transcript::Line> {
        (0..count)
            .map(|n| crate::transcript::Line { n, kind: crate::transcript::Kind::User, at: None, text: text.to_owned(), tool: None, cont: false, call: None, of: None, hub: false })
            .collect()
    }

    fn numbers(out: &Out) -> (Vec<i64>, bool) {
        let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
        let ns = value["lines"].as_array().unwrap().iter().map(|l| l["n"].as_i64().unwrap()).collect();
        (ns, value["more"].as_bool().unwrap())
    }

    #[test]
    fn a_sessions_own_title_goes_in_its_row() {
        let mut found = Session::parse(r#"{"session_id":"s1","state":"done","first_prompt":"Почини шапку"}"#).unwrap();
        let row = |session: &Session| serde_json::from_str::<serde_json::Value>(&session_row(session).text()).unwrap();
        assert!(row(&found).get("title").is_none());
        found.title = Some("Шапка".to_owned());
        let value = row(&found);
        assert_eq!((value["title"].as_str(), value["task"].as_str()), (Some("Шапка"), Some("Почини шапку")));
    }

    fn session_row(found: &Session) -> Out {
        session(found, State::Done, None, "m1", None, false, false, false)
    }

    #[test]
    fn a_closed_session_says_it_can_go_on_unless_it_runs_here() {
        let found = Session::parse(r#"{"session_id":"s1","state":"ended"}"#).unwrap();
        let row = |writable, resumable| serde_json::from_str::<serde_json::Value>(&session(&found, State::Ended, None, "m1", None, writable, false, resumable).text()).unwrap();
        assert_eq!(row(false, true)["resumable"], true);
        assert!(row(false, false).get("resumable").is_none());
        let inbox: serde_json::Value = serde_json::from_str(&session(&found, State::Done, None, "m1", None, false, true, false).text()).unwrap();
        assert!(inbox["inbox"] == true && inbox.get("writable").is_none());
        assert!(row(true, true).get("resumable").is_none() && row(true, true)["writable"] == true);
    }

    #[test]
    fn a_session_log_page_ends_at_the_newest_and_goes_back_or_on() {
        let lines = transcript_lines(1200, "x");
        let (last, more) = numbers(&session_log("s", &lines, 9, None, None));
        assert_eq!((last.len(), last[0], *last.last().unwrap(), more), (LOG_PAGE_LINES, 700, 1199, true));
        let (earlier, more) = numbers(&session_log("s", &lines, 9, Some(200), None));
        assert_eq!((earlier.len(), earlier[0], *earlier.last().unwrap(), more), (200, 0, 199, false));
        let (newer, more) = numbers(&session_log("s", &lines, 9, None, Some(1195)));
        assert_eq!((newer, more), (vec![1196, 1197, 1198, 1199], false));
        assert_eq!(numbers(&session_log("s", &[], 0, None, Some(3))), (vec![], false));
        // A page stays under the frame's size; one line alone always goes.
        let big = transcript_lines(20, &"я".repeat(8000));
        let (page, more) = numbers(&session_log("s", &big, 9, None, None));
        assert!(page.len() < 20 && more && session_log("s", &big, 9, None, None).bytes().len() < 60_000);
        assert_eq!(session_log("s", &big, 9, Some(1), None).text().matches("\"n\"").count(), 1);
    }

    #[test]
    fn a_patch_puts_what_changed_and_deletes_what_went() {
        let old: Collections = vec![("sessions", vec![item("a", 1), item("b", 1)]), ("runs", vec![item("r", 1)])];
        let new: Collections = vec![("sessions", vec![item("a", 1), item("c", 1)]), ("runs", vec![item("r", 2)])];
        let ops: Vec<String> = diff(&old, &new).iter().map(Out::text).collect();
        assert_eq!(
            ops,
            vec![
                r#"{"op":"put","c":"sessions","v":{"id":"c","n":1}}"#,
                r#"{"op":"del","c":"sessions","id":"b"}"#,
                r#"{"op":"put","c":"runs","v":{"id":"r","n":2}}"#,
            ]
        );
    }

    #[test]
    fn revisions_move_only_on_change() {
        let mut sent = Sent::default();
        let first: Collections = vec![("sessions", vec![item("a", 1)])];
        assert!(sent.patch(first.clone()).is_none(), "no patch before a state");
        let state = sent.state(first.clone()).text();
        assert!(state.starts_with(r#"{"rev":1,"c":{"computers":[],"sessions":[{"id":"a","n":1}],"requests":[]"#), "{state}");
        assert!(sent.state(first.clone()).text().starts_with(r#"{"rev":1,"#));
        assert!(sent.patch(first.clone()).is_none());
        let patch = sent.patch(vec![("sessions", vec![item("a", 2)])]).unwrap().text();
        assert_eq!(patch, r#"{"rev":2,"base":1,"ops":[{"op":"put","c":"sessions","v":{"id":"a","n":2}}]}"#);
    }

    #[test]
    fn project_keys_are_short_and_stable() {
        let key = project_key("C:\\Users\\Олег\\Projects\\AIHubBar");
        assert_eq!(key.len(), 16);
        assert_eq!(key, project_key("C:\\Users\\Олег\\Projects\\AIHubBar"));
        assert_ne!(key, project_key("C:\\Users\\Олег\\Projects\\Other"));
    }

    #[test]
    fn texts_are_cut_to_one_line() {
        assert_eq!(cut("один\nдва", 200), "один два");
        assert_eq!(cut("абвгд", 3), "абв…");
        assert_eq!(agent(None), "claude");
        assert_eq!(agent(Some("codex")), "codex");
        assert_eq!(agent(Some("antigravity")), "other");
    }

    fn remote(state: crate::remote::RunState, tidied: bool) -> crate::remote::RemoteRun {
        crate::remote::RemoteRun {
            id: "11111111-2222-4333-8444-555555555555".into(),
            folder: "/Users/o/Projects/Cantero".into(),
            branch: Some("cb/fix-header".into()),
            started: Some(1_764_420_000.4),
            finished: Some(1_764_420_600.0),
            state,
            summary: Some("Готово
два".into()),
            cost: Some(0.4567),
            log_size: 10,
            task: Some("Почини шапку".into()),
            tidied,
            pending: true,
            expires: None,
            workdir: None,
        }
    }

    #[test]
    fn other_computers_runs_are_written_as_the_mac_writes_them() {
        let now = DateTime::from_timestamp(1_764_421_000, 0).unwrap();
        let run = remote_run(&remote(crate::remote::RunState::Succeeded, false), "m1", now).text();
        assert_eq!(
            run,
            r#"{"id":"11111111-2222-4333-8444-555555555555","computer":"m1","agent":"claude","project":"Cantero","title":null,"task":"Почини шапку","state":"succeeded","paused_by_limit":false,"started_at":1764420000,"finished_at":1764420600,"summary":"Готово два","branch":"cb/fix-header","branch_pending":true,"pr":null,"tokens":null,"cost_usd":0.46}"#
        );
        let tidied = remote_run(&remote(crate::remote::RunState::Stopped, true), "m1", now).text();
        assert!(tidied.contains(r#""branch":null,"branch_pending":false"#), "{tidied}");
    }

    fn model(name: &str, input: f64, released: &str) -> crate::economics::ModelPrice {
        serde_json::from_value(serde_json::json!({"provider": "openai", "model": name, "name": name, "input": input, "output": input * 4.0, "released": released})).unwrap()
    }

    #[test]
    fn economics_lists_the_cheapest_recent_models_and_prices_days_only_with_a_price() {
        let now = DateTime::from_timestamp(1_764_421_000, 0).unwrap();
        let mut models: Vec<_> = (0..25).map(|i| model(&format!("m{i:02}"), 10.0 - i as f64 * 0.1, "2026-06-01")).collect();
        models.push(model("old-cheap", 0.01, "2020-01-01"));
        let day = crate::token_usage::UsageDay { day: "2025-11-28".into(), input: 1_000_000, output: 100_000, ..Default::default() };
        let speeds = Default::default();
        let without = economics("question", std::slice::from_ref(&day), None, &models, &speeds, None, now).text();
        assert!(without.starts_with(r#"{"size":"question","days":[],"models":[{"id":"openai/m24""#), "{without}");
        assert!(!without.contains("old-cheap") && without.matches(r#""provider":"openai""#).count() == 20);
        let priced = economics("feature", &[day], Some((3.0, 15.0)), &models, &speeds, Some(now), now).text();
        assert!(priced.contains(r#"{"day":"2025-11-28","model":"claude-code","tokens":1100000,"cost_usd":4.5}"#), "{priced}");
        assert!(priced.ends_with(r#""read_at":1764421000}"#));
    }

    #[test]
    fn each_computer_has_one_id_on_the_phone() {
        let machines: Vec<String> = ["m-air", "m-mini", "m-old", "m-dup"].map(String::from).to_vec();
        let reported: std::collections::BTreeMap<String, String> = [
            ("m-air", "AAAAAAAA-0000-4000-8000-000000000001"),
            ("m-mini", "HUB"),
            ("m-dup", "AAAAAAAA-0000-4000-8000-000000000001"),
        ]
        .into_iter()
        .map(|(a, b)| (a.to_owned(), b.to_owned()))
        .collect();
        let ids = ComputerIds::new("HUB", &machines, &reported);
        assert_eq!(ids.computer("m-air"), "AAAAAAAA-0000-4000-8000-000000000001");
        assert_eq!(ids.computer("m-mini"), "m-mini", "this hub's own id is not taken");
        assert_eq!(ids.computer("m-old"), "m-old", "an older helper reports none");
        assert_eq!(ids.computer("m-dup"), "m-dup", "an id already taken stays with the first");
        assert_eq!(ids.machine("AAAAAAAA-0000-4000-8000-000000000001").as_deref(), Some("m-air"));
        assert_eq!(ids.machine("m-air").as_deref(), Some("m-air"), "the old id still reaches it");
        assert_eq!(ids.machine("nobody"), None);
    }

    #[test]
    fn answers_are_written_as_the_mac_writes_them() {
        assert_eq!(reply(true, None, None, Some("run-1")).text(), r#"{"ok":true,"id":"run-1"}"#);
        assert_eq!(reply(false, Some("failed"), Some("нет"), None).text(), r#"{"ok":false,"error":{"code":"failed","text":"нет"}}"#);
        assert_eq!(question("limit", "Сессия на 92 %").text(), r#"{"ok":false,"error":null,"question":{"kind":"limit","text":"Сессия на 92 %"}}"#);
        let entries: Vec<(&str, String)> = (0..250).map(|i| ("text", format!("строка {i}"))).collect();
        let page = run_log("r", &entries, 10).text();
        assert!(page.starts_with(r#"{"id":"r","after":10,"lines":[{"kind":"text","text":"строка 10"}"#) && page.ends_with(r#""more":true}"#), "{page}");
        assert!(run_log("r", &entries, 900).text().ends_with(r#""after":250,"lines":[],"more":false}"#));
        assert_eq!(hub(Some(true), Some(1_234_567_890), true).text(), r#"{"id":"hub","keep_awake":true,"free_bytes":1200000000,"tasks_allowed":true}"#);
        assert_eq!(hub(None, None, false).text(), r#"{"id":"hub","keep_awake":null,"free_bytes":null,"tasks_allowed":false}"#);
    }
}
