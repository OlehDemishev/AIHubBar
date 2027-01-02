//! A session's conversation, read from its agent's own file (docs/specs/SPEC-remote-sessions.md, stage 1), as the Mac's
//! `SessionTranscript`: Claude Code's JSONL at the hooks' `transcript_path`, Codex's `rollout-*.jsonl`. The lines are the
//! wire's `session.log` lines (AIHubBar-mobile protocol/README.md «Reading and working in a session»): numbered from 0
//! in the order they were written, a text past `MAX_TEXT` characters going on in the next lines marked `cont`, nothing
//! cut.

use crate::i18n::Strings;
use crate::sessions::Session;
use chrono::{DateTime, Utc};
use serde_json::{Map, Value};
use std::collections::HashMap;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::time::Instant;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// The person's message.
    User,
    /// The agent's text (Markdown).
    Assistant,
    /// A tool call: `tool` its name, the text its input in one line.
    Tool,
    /// What a tool call gave.
    Result,
    Error,
    /// A compaction, a command the person ran in the session.
    Note,
}

impl Kind {
    pub fn as_str(self) -> &'static str {
        match self {
            Kind::User => "user",
            Kind::Assistant => "assistant",
            Kind::Tool => "tool",
            Kind::Result => "result",
            Kind::Error => "error",
            Kind::Note => "note",
        }
    }

    pub fn parse(text: &str) -> Option<Kind> {
        [Kind::User, Kind::Assistant, Kind::Tool, Kind::Result, Kind::Error, Kind::Note].into_iter().find(|kind| kind.as_str() == text)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct Line {
    pub n: usize,
    pub kind: Kind,
    pub at: Option<DateTime<Utc>>,
    pub text: String,
    pub tool: Option<String>,
    /// Goes on from the line before: one text longer than `MAX_TEXT`.
    pub cont: bool,
    /// The agent's own id of a tool call (never on the wire).
    pub call: Option<String>,
    /// On a result: the `n` of the tool call it belongs to.
    pub of: Option<usize>,
    /// The person's, written from AI Hub Bar into a session open elsewhere (`via: "hub"` on the wire).
    pub hub: bool,
}

/// One part of a record, before it is numbered and split.
#[derive(Debug, Clone, PartialEq)]
struct Part {
    kind: Kind,
    text: String,
    tool: Option<String>,
    /// The agent's id of the tool call this is, or is the result of.
    call: Option<String>,
    hub: bool,
}

impl Part {
    fn new(kind: Kind, text: impl Into<String>) -> Part {
        Part { kind, text: text.into(), tool: None, call: None, hub: false }
    }

    fn of_call(mut self, id: Option<&str>) -> Part {
        self.call = id.map(str::to_owned);
        self
    }

    fn is_result(&self) -> bool {
        matches!(self.kind, Kind::Result | Kind::Error)
    }
}

/// The wire's limit for one line's text, in characters.
pub const MAX_TEXT: usize = 8000;

/// How many lines back a result's tool call is looked for.
const CALL_REACH: usize = 2000;

/// The texts the reader writes itself, in the app's language.
#[derive(Debug, Clone)]
pub struct Labels {
    pub image: String,
    pub compacted: String,
    pub stopped: String,
}

impl Labels {
    pub fn of(s: &Strings) -> Labels {
        Labels { image: s.t("[изображение]").to_owned(), compacted: s.t("Контекст сжат").to_owned(), stopped: s.t("Ответ остановлен").to_owned() }
    }
}

/// Every line of a whole file's text (for tests and one-off reads; a live session uses `Reader`).
pub fn lines_of(text: &str, labels: &Labels) -> Vec<Line> {
    let mut lines = Vec::new();
    for record in text.split('\n') {
        append(record, &mut lines, labels);
    }
    lines
}

fn append(record: &str, lines: &mut Vec<Line>, labels: &Labels) {
    let record = record.trim_end_matches('\r');
    if !record.starts_with('{') {
        return;
    }
    let Ok(Value::Object(object)) = serde_json::from_str::<Value>(record) else { return };
    let at = object.get("timestamp").or_else(|| object.get("created_at")).and_then(Value::as_str).and_then(date);
    for part in parts(&object, labels) {
        let mut chunks = chunked(&part.text);
        if chunks.is_empty() {
            chunks.push(String::new());
        }
        let of = part.call.as_ref().filter(|_| part.is_result()).and_then(|call| {
            lines.iter().rev().take(CALL_REACH).find(|line| line.kind == Kind::Tool && !line.cont && line.call.as_ref() == Some(call)).map(|line| line.n)
        });
        let call = if part.is_result() { None } else { part.call.clone() };
        for (index, chunk) in chunks.into_iter().enumerate() {
            let of = of.filter(|_| index == 0);
            lines.push(Line { n: lines.len(), kind: part.kind, at, text: chunk, tool: part.tool.clone(), cont: index > 0, call: call.clone(), of, hub: part.hub });
        }
    }
}

/// The parts of one record: a Codex record has a `payload`, a Claude Code one a `message`.
fn parts(record: &Map<String, Value>, labels: &Labels) -> Vec<Part> {
    if let Some(Value::Object(payload)) = record.get("payload") {
        return if str_of(record, "type") == Some("response_item") { codex_parts(payload) } else { Vec::new() };
    }
    // Only agy numbers its steps.
    if record.contains_key("step_index") {
        return antigravity_parts(record);
    }
    claude_parts(record, labels)
}

fn str_of<'a>(object: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    object.get(key).and_then(Value::as_str)
}

fn bool_of(object: &Map<String, Value>, key: &str) -> bool {
    object.get(key).and_then(Value::as_bool) == Some(true)
}

fn blocks(value: Option<&Value>) -> impl Iterator<Item = &Map<String, Value>> {
    value.and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_object)
}

// Claude Code

/// The person's own message written from AI Hub Bar into an open session (`inbox`): Claude Code keeps it as another
/// process's, with words of its own around it, or, when it came in the middle of an answer, as an attachment.
fn hub_message(record: &Map<String, Value>) -> Option<Part> {
    let is_peer = |holder: &Map<String, Value>| holder.get("origin").and_then(|o| o.get("kind")).and_then(Value::as_str) == Some("peer");
    let text = match str_of(record, "type")? {
        "user" if is_peer(record) => {
            let text = record.get("message")?.get("content")?.as_str()?;
            match text.strip_prefix("Another Claude session sent a message:\n") {
                // From the end: the person's own words can be the same.
                Some(rest) => rest.rfind("\n\nThis came from another Claude session").map_or(rest, |end| &rest[..end]),
                None => text,
            }
        }
        "attachment" => {
            let attachment = record.get("attachment")?.as_object().filter(|a| str_of(a, "type") == Some("queued_command") && is_peer(a))?;
            str_of(attachment, "prompt")?
        }
        _ => return None,
    };
    let text = text.strip_prefix(crate::inbox::PREFIX)?.trim();
    (!text.is_empty()).then(|| Part { hub: true, ..Part::new(Kind::User, text) })
}

fn claude_parts(record: &Map<String, Value>, labels: &Labels) -> Vec<Part> {
    if !bool_of(record, "isSidechain") {
        if let Some(part) = hub_message(record) {
            return vec![part];
        }
    }
    // A subagent's own conversation and the text Claude Code adds for itself (what it compacted, too) are not the
    // person's conversation.
    if bool_of(record, "isSidechain") || bool_of(record, "isMeta") || bool_of(record, "isCompactSummary") {
        return Vec::new();
    }
    let message = record.get("message").and_then(Value::as_object);
    let content = message.and_then(|m| m.get("content"));
    match str_of(record, "type") {
        Some("user") => {
            if let Some(text) = content.and_then(Value::as_str) {
                return user_text(text, labels).into_iter().collect();
            }
            blocks(content)
                .filter_map(|block| match str_of(block, "type") {
                    Some("text") => str_of(block, "text").and_then(|text| user_text(text, labels)),
                    Some("tool_result") => {
                        let text = result_text(block.get("content"), labels);
                        Some(Part::new(if bool_of(block, "is_error") { Kind::Error } else { Kind::Result }, text).of_call(str_of(block, "tool_use_id")))
                    }
                    Some("image") => Some(Part::new(Kind::User, labels.image.clone())),
                    _ => None,
                })
                .collect()
        }
        Some("assistant") => blocks(content)
            .filter_map(|block| match str_of(block, "type") {
                Some("text") => {
                    let text = str_of(block, "text").unwrap_or("").trim();
                    (!text.is_empty()).then(|| Part::new(Kind::Assistant, text))
                }
                Some("tool_use") => {
                    let name = str_of(block, "name").unwrap_or("tool").to_owned();
                    let input = block.get("input").and_then(Value::as_object).cloned().unwrap_or_default();
                    Some(Part { kind: Kind::Tool, text: tool_input(&input), tool: Some(name), call: str_of(block, "id").map(str::to_owned), hub: false })
                }
                _ => None, // thinking is not shown
            })
            .collect(),
        Some("system") if str_of(record, "subtype") == Some("compact_boundary") => vec![Part::new(Kind::Note, labels.compacted.clone())],
        _ => Vec::new(),
    }
}

/// The person's text, or what a slash command stands for; None for text Claude Code adds around commands.
fn user_text(raw: &str, labels: &Labels) -> Option<Part> {
    let text = raw.trim();
    if text.is_empty() {
        return None;
    }
    if text.starts_with("<command-name>") {
        let name = between(text, "<command-name>", "</command-name>").unwrap_or_default();
        let args = between(text, "<command-args>", "</command-args>").unwrap_or_default();
        let joined = [name, args].into_iter().filter(|s| !s.is_empty()).collect::<Vec<_>>().join(" ");
        return Some(Part::new(Kind::Note, joined));
    }
    if text.starts_with("<local-command-stdout>") {
        let output = between(text, "<local-command-stdout>", "</local-command-stdout>").unwrap_or_default();
        return (!output.is_empty()).then(|| Part::new(Kind::Result, output));
    }
    if text == "[Request interrupted by user]" || text == "[Request interrupted by user for tool use]" {
        return Some(Part::new(Kind::Note, labels.stopped.clone()));
    }
    if text.starts_with("<local-command-caveat>") || text.starts_with("<system-reminder>") {
        return None;
    }
    Some(Part::new(Kind::User, text))
}

fn result_text(content: Option<&Value>, labels: &Labels) -> String {
    if let Some(text) = content.and_then(Value::as_str) {
        return text.to_owned();
    }
    blocks(content)
        .map(|block| if str_of(block, "type") == Some("image") { labels.image.clone() } else { str_of(block, "text").unwrap_or("").to_owned() })
        .filter(|text| !text.is_empty())
        .collect::<Vec<_>>()
        .join("\n")
}

/// A tool call's input in one line: the command, the path, the pattern — else its JSON (keys sorted).
pub fn tool_input(input: &Map<String, Value>) -> String {
    for key in ["command", "cmd", "file_path", "path", "pattern", "url", "query", "description"] {
        match input.get(key) {
            Some(Value::String(text)) if !text.is_empty() => return text.clone(),
            Some(Value::Array(items)) if !items.is_empty() && items.iter().all(Value::is_string) => {
                let parts: Vec<&str> = items.iter().filter_map(Value::as_str).collect();
                return shell_line(&parts);
            }
            _ => {}
        }
    }
    if input.is_empty() {
        return String::new();
    }
    // serde_json's map keeps keys sorted (no `preserve_order`), as the Mac's `.sortedKeys`.
    serde_json::to_string(&Value::Object(input.clone())).unwrap_or_default()
}

/// `["bash", "-lc", "npm test"]` as `npm test`; other argument lists joined with spaces.
fn shell_line(parts: &[&str]) -> String {
    if parts.len() == 3 && ["-lc", "-c"].contains(&parts[1]) {
        return parts[2].to_owned();
    }
    parts.join(" ")
}

// Codex

fn codex_parts(payload: &Map<String, Value>) -> Vec<Part> {
    let call = str_of(payload, "call_id");
    match str_of(payload, "type") {
        Some("message") => {
            let text = blocks(payload.get("content")).filter_map(|b| str_of(b, "text")).collect::<Vec<_>>().join("\n");
            let text = text.trim();
            if text.is_empty() {
                return Vec::new();
            }
            match str_of(payload, "role") {
                Some("assistant") => vec![Part::new(Kind::Assistant, text)],
                Some("user") => {
                    // Codex puts its environment and the project's instructions in the conversation as the person's text.
                    let added = ["<environment_context>", "<user_instructions>", "<permissions", "# AGENTS.md"];
                    if added.iter().any(|prefix| text.starts_with(prefix)) {
                        Vec::new()
                    } else {
                        vec![Part::new(Kind::User, text)]
                    }
                }
                _ => Vec::new(), // developer: Codex's own instructions
            }
        }
        Some("function_call" | "local_shell_call") => {
            let name = str_of(payload, "name").unwrap_or("shell").to_owned();
            let arguments = str_of(payload, "arguments")
                .and_then(|text| serde_json::from_str::<Value>(text).ok())
                .and_then(|value| value.as_object().cloned())
                .or_else(|| payload.get("action").and_then(Value::as_object).cloned())
                .unwrap_or_default();
            vec![Part { kind: Kind::Tool, text: tool_input(&arguments), tool: Some(name), call: call.map(str::to_owned), hub: false }]
        }
        Some("custom_tool_call") => {
            let input = str_of(payload, "input").unwrap_or("");
            // apply_patch's input is the whole patch: its first file line says what it is about.
            let line = input.split('\n').find(|l| l.starts_with("*** ") && !l.starts_with("*** Begin"));
            let tool = str_of(payload, "name").unwrap_or("tool").to_owned();
            vec![Part { kind: Kind::Tool, text: line.unwrap_or(input).to_owned(), tool: Some(tool), call: call.map(str::to_owned), hub: false }]
        }
        Some("function_call_output" | "custom_tool_call_output") => {
            // A string (sometimes JSON with `output` inside), an object with `output`, or since 0.17x a list of text parts.
            let text = match payload.get("output") {
                Some(Value::String(text)) => codex_output(text),
                Some(Value::Object(object)) => str_of(object, "output").unwrap_or("").to_owned(),
                Some(Value::Array(items)) => {
                    items.iter().filter_map(|i| i.get("text").and_then(Value::as_str)).collect::<String>().trim().to_owned()
                }
                _ => String::new(),
            };
            let failed = codex_failed(payload.get("output"), &text);
            vec![Part::new(if failed { Kind::Error } else { Kind::Result }, text).of_call(call)]
        }
        _ => Vec::new(), // reasoning is not shown
    }
}

/// Codex marks no output as failed: the command's exit code says it, in `metadata` or in the lines above the output.
fn codex_failed(output: Option<&Value>, text: &str) -> bool {
    let wrapped = match output {
        Some(Value::String(raw)) if raw.starts_with('{') => serde_json::from_str::<Value>(raw).ok(),
        other => other.cloned(),
    };
    if let Some(code) = wrapped.as_ref().and_then(|value| value.get("metadata")?.get("exit_code")?.as_i64()) {
        return code != 0;
    }
    text.lines()
        .take(6)
        .take_while(|line| line.trim() != "Output:")
        .find_map(|line| line.strip_prefix("Exit code: ").or_else(|| line.strip_prefix("Process exited with code "))?.trim().parse::<i64>().ok())
        .is_some_and(|code| code != 0)
}

/// A tool's output, which Codex sometimes wraps as `{"output": …, "metadata": …}` in a string.
fn codex_output(text: &str) -> String {
    if text.starts_with('{') {
        if let Ok(Value::Object(object)) = serde_json::from_str::<Value>(text) {
            if let Some(output) = str_of(&object, "output") {
                return output.to_owned();
            }
        }
    }
    text.to_owned()
}

// Helpers

/// A text in parts of at most `MAX_TEXT` characters; nothing for an empty one.
pub fn chunked(text: &str) -> Vec<String> {
    let mut chunks = Vec::new();
    let mut current = String::new();
    let mut count = 0;
    for c in text.chars() {
        if count == MAX_TEXT {
            chunks.push(std::mem::take(&mut current));
            count = 0;
        }
        current.push(c);
        count += 1;
    }
    if !current.is_empty() {
        chunks.push(current);
    }
    chunks
}

// Antigravity (`brain/<id>/.system_generated/logs/transcript_full.jsonl`, agy 1.6.4)

fn antigravity_parts(record: &Map<String, Value>) -> Vec<Part> {
    let content = str_of(record, "content").unwrap_or("").trim();
    match str_of(record, "type") {
        Some("USER_INPUT") => {
            // Around the person's text agy writes the time and what was changed in its settings.
            let text = between(content, "<USER_REQUEST>", "</USER_REQUEST>").unwrap_or(content);
            if text.is_empty() { Vec::new() } else { vec![Part::new(Kind::User, text)] }
        }
        Some("PLANNER_RESPONSE") => {
            // Its thinking is not shown.
            let mut parts = if content.is_empty() { Vec::new() } else { vec![Part::new(Kind::Assistant, content)] };
            parts.extend(blocks(record.get("tool_calls")).map(|call| Part {
                kind: Kind::Tool,
                text: call.get("args").and_then(Value::as_object).map(antigravity_input).unwrap_or_default(),
                tool: Some(str_of(call, "name").unwrap_or("tool").to_owned()),
                call: None,
                hub: false,
            }));
            parts
        }
        Some("GENERIC") => {
            // Every result starts with when it ran.
            let text = content.split('\n').skip_while(|line| line.starts_with("Created At: ") || line.starts_with("Completed At: ")).collect::<Vec<_>>().join("\n");
            let text = text.trim();
            let failed = matches!(str_of(record, "status"), Some("ERROR" | "CANCELED"));
            if text.is_empty() { Vec::new() } else { vec![Part::new(if failed { Kind::Error } else { Kind::Result }, text)] }
        }
        _ => Vec::new(), // messages agy writes to itself
    }
}

/// agy's tools name their inputs with capitals: the command, the file, else what `tool_input` makes of the rest.
fn antigravity_input(args: &Map<String, Value>) -> String {
    for key in ["CommandLine", "Path", "TargetFile", "AbsolutePath", "DirectoryPath", "Query", "Url"] {
        if let Some(text) = str_of(args, key).filter(|text| !text.is_empty()) {
            return text.to_owned();
        }
    }
    let mut rest = args.clone();
    rest.remove("toolSummary");
    tool_input(&rest)
}

fn between<'a>(text: &'a str, start: &str, end: &str) -> Option<&'a str> {
    let from = text.find(start)? + start.len();
    let to = text[from..].find(end)? + from;
    Some(text[from..to].trim())
}

fn date(text: &str) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(text).ok().map(|d| d.with_timezone(&Utc))
}

// Reading a live file

/// Reads a transcript as it grows: only the bytes added since the last read are parsed, so a long session costs one
/// read of its new part. A file that got shorter (rewritten) is read again from the start.
#[derive(Debug)]
pub struct Reader {
    path: PathBuf,
    lines: Vec<Line>,
    offset: u64,
    /// The start of a record not finished yet when the file was last read.
    carry: Vec<u8>,
}

impl Reader {
    pub fn new(path: PathBuf) -> Reader {
        Reader { path, lines: Vec::new(), offset: 0, carry: Vec::new() }
    }

    pub fn lines(&self) -> &[Line] {
        &self.lines
    }

    /// How far the file was read, in bytes: the conversation's `log_rev` (it grows when the file does).
    pub fn rev(&self) -> i64 {
        self.offset as i64
    }

    /// Reads what was added; true when there are new lines.
    pub fn read(&mut self, labels: &Labels) -> bool {
        let Ok(mut file) = std::fs::File::open(&self.path) else { return false };
        let size = file.metadata().map(|m| m.len()).unwrap_or(0);
        if size < self.offset {
            self.lines.clear();
            self.offset = 0;
            self.carry.clear();
        }
        if size <= self.offset || file.seek(SeekFrom::Start(self.offset)).is_err() {
            return false;
        }
        let mut added = Vec::new();
        if file.take(size - self.offset).read_to_end(&mut added).is_err() || added.is_empty() {
            return false;
        }
        self.offset += added.len() as u64;
        let mut data = std::mem::take(&mut self.carry);
        data.extend_from_slice(&added);
        let before = self.lines.len();
        let mut start = 0;
        while let Some(newline) = data[start..].iter().position(|&b| b == b'\n') {
            let record = String::from_utf8_lossy(&data[start..start + newline]);
            append(&record, &mut self.lines, labels);
            start += newline + 1;
        }
        self.carry = data[start..].to_vec();
        self.lines.len() != before
    }
}

/// The transcripts being looked at, each read once and then only as it grows; the one looked at longest ago goes first.
#[derive(Debug, Default)]
pub struct Cache {
    readers: HashMap<PathBuf, (Reader, Instant)>,
}

impl Cache {
    /// Files kept read at once.
    pub const KEEP: usize = 8;

    /// The file's lines as they are now, and how far it was read (`log_rev`).
    pub fn lines(&mut self, path: &Path, labels: &Labels) -> (Vec<Line>, i64) {
        let entry = self.readers.entry(path.to_owned()).or_insert_with(|| (Reader::new(path.to_owned()), Instant::now()));
        entry.0.read(labels);
        entry.1 = Instant::now();
        let read = (entry.0.lines().to_vec(), entry.0.rev());
        if self.readers.len() > Self::KEEP {
            if let Some(oldest) = self.readers.iter().min_by_key(|(_, (_, used))| *used).map(|(p, _)| p.clone()) {
                self.readers.remove(&oldest);
            }
        }
        read
    }
}

/// The transcript file a local Claude Code or Codex session's hooks named, with its size: an absolute path to a regular
/// `.jsonl` file, else None. Only this path is ever read for a session — never one from elsewhere (nor one from the
/// wire).
pub fn file_of(session: &Session) -> Option<(PathBuf, u64)> {
    let agent = session.agent.as_deref().unwrap_or("claude");
    if !["claude", "codex", "antigravity"].contains(&agent) {
        return None;
    }
    let path = Path::new(session.transcript_path.as_deref()?);
    if !path.is_absolute() || path.extension().and_then(|e| e.to_str()) != Some("jsonl") {
        return None;
    }
    let meta = std::fs::metadata(path).ok().filter(std::fs::Metadata::is_file)?;
    Some((path.to_owned(), meta.len()))
}

/// The session's `log_rev`: its transcript's size, which grows as the conversation does; None when it has none.
pub fn log_rev(session: &Session) -> Option<i64> {
    file_of(session).map(|(_, size)| size as i64)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn labels() -> Labels {
        Labels { image: "[изображение]".into(), compacted: "Контекст сжат".into(), stopped: "Ответ остановлен".into() }
    }

    fn kinds(lines: &[Line]) -> Vec<(&'static str, &str, Option<&str>)> {
        lines.iter().map(|l| (l.kind.as_str(), l.text.as_str(), l.tool.as_deref())).collect()
    }

    #[test]
    fn messages_from_the_hub_are_the_persons() {
        let labels = Labels { image: "i".into(), compacted: "c".into(), stopped: "s".into() };
        let told = |text: &str, peer: &str| serde_json::json!({"type": "user", "isMeta": true, "origin": {"kind": peer}, "message": {"role": "user", "content": text}}).to_string();
        let wrapped = |text: &str| told(&format!("Another Claude session sent a message:\n{text}\n\nThis came from another Claude session — not typed by your user."), "peer");
        let queued = r#"{"type":"attachment","attachment":{"type":"queued_command","prompt":"From AI Hub Bar: в середине","origin":{"kind":"peer"}}}"#;
        let file = [
            wrapped("From AI Hub Bar: почини\n\nThis came from another Claude session"),
            told("From AI Hub Bar: коротко", "peer"),
            queued.to_owned(),
            wrapped("a real other session's"),
            told("From AI Hub Bar: не от приложения", "human"),
        ]
        .join("\n");
        let lines = lines_of(&file, &labels);
        assert_eq!(lines.iter().map(|l| (l.kind, l.text.as_str(), l.hub)).collect::<Vec<_>>(), [
            (Kind::User, "почини\n\nThis came from another Claude session", true),
            (Kind::User, "коротко", true),
            (Kind::User, "в середине", true),
        ]);
    }

    #[test]
    fn a_claude_code_conversation_reads_as_the_macs() {
        let text = [
            r#"{"type":"user","timestamp":"2026-12-04T10:00:00.123Z","message":{"role":"user","content":"Почини тесты"}}"#,
            r#"{"type":"user","isMeta":true,"message":{"content":"Caveat"}}"#,
            r#"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"…"},{"type":"text","text":"  Смотрю.  "},{"type":"tool_use","name":"Bash","input":{"command":"npm test","description":"Run"}}]}}"#,
            r#"{"type":"user","message":{"content":[{"type":"tool_result","content":"1 failed","is_error":true}]}}"#,
            r#"{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"text","text":"ok"},{"type":"image"}]}]}}"#,
            r#"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"subagent"}]}}"#,
            r#"{"type":"user","message":{"content":"<command-name>/compact</command-name>\n<command-args>keep tests</command-args>"}}"#,
            r#"{"type":"user","message":{"content":"<local-command-stdout>Compacted</local-command-stdout>"}}"#,
            r#"{"type":"user","message":{"content":"<system-reminder>x</system-reminder>"}}"#,
            r#"{"type":"system","subtype":"compact_boundary"}"#,
            r#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Odd","input":{"b":1,"a":"x"}}]}}"#,
            "not json",
        ]
        .join("\n");
        let lines = lines_of(&text, &labels());
        assert_eq!(
            kinds(&lines),
            vec![
                ("user", "Почини тесты", None),
                ("assistant", "Смотрю.", None),
                ("tool", "npm test", Some("Bash")),
                ("error", "1 failed", None),
                ("result", "ok\n[изображение]", None),
                ("note", "/compact keep tests", None),
                ("result", "Compacted", None),
                ("note", "Контекст сжат", None),
                ("tool", r#"{"a":"x","b":1}"#, Some("Odd")),
            ]
        );
        assert_eq!(lines[0].at.map(|d| d.timestamp()), Some(1_796_378_400));
        assert!(lines.iter().enumerate().all(|(i, l)| l.n == i));
    }

    #[test]
    fn a_codex_rollout_reads_as_the_macs() {
        let text = [
            r#"{"type":"session_meta","payload":{"id":"x"}}"#,
            r#"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>cwd</environment_context>"}]}}"#,
            r#"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Add a test"}]}}"#,
            r#"{"type":"response_item","payload":{"type":"message","role":"developer","content":[{"type":"input_text","text":"rules"}]}}"#,
            r#"{"type":"response_item","payload":{"type":"reasoning","summary":[]}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{\"command\":[\"bash\",\"-lc\",\"cargo test\"]}"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call_output","output":"{\"output\":\"ok\",\"metadata\":{}}"}}"#,
            r#"{"type":"response_item","payload":{"type":"custom_tool_call","name":"apply_patch","input":"*** Begin Patch\n*** Update File: src/a.rs\n@@"}}"#,
            r#"{"type":"response_item","payload":{"type":"custom_tool_call_output","output":[{"type":"text","text":" done "}]}}"#,
            r#"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Готово"}]}}"#,
        ]
        .join("\n");
        assert_eq!(
            kinds(&lines_of(&text, &labels())),
            vec![
                ("user", "Add a test", None),
                ("tool", "cargo test", Some("shell")),
                ("result", "ok", None),
                ("tool", "*** Update File: src/a.rs", Some("apply_patch")),
                ("result", "done", None),
                ("assistant", "Готово", None),
            ]
        );
    }

    #[test]
    fn a_result_names_its_call_and_a_failed_command_is_an_error() {
        let text = [
            r#"{"type":"response_item","payload":{"type":"function_call","call_id":"a","name":"shell_command","arguments":"{\"command\":\"ls\"}"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call","call_id":"b","name":"shell_command","arguments":"{\"command\":\"npm test\"}"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call_output","call_id":"b","output":"Exit code: 1\nWall time: 1 seconds\nOutput:\nfailed"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call_output","call_id":"a","output":"Exit code: 0\nOutput:\nExit code: 5"}}"#,
            r#"{"type":"response_item","payload":{"type":"function_call_output","call_id":"gone","output":"Output:\nExit code: 5"}}"#,
        ]
        .join("\n");
        let lines = lines_of(&text, &labels());
        assert_eq!(lines.iter().map(|l| (l.kind, l.of)).collect::<Vec<_>>(), [(Kind::Tool, None), (Kind::Tool, None), (Kind::Error, Some(1)), (Kind::Result, Some(0)), (Kind::Result, None)]);
        let claude = [
            r#"{"type":"user","isCompactSummary":true,"message":{"content":"This session is being continued"}}"#,
            r#"{"type":"user","message":{"content":[{"type":"text","text":"[Request interrupted by user]"}]}}"#,
        ]
        .join("\n");
        assert_eq!(kinds(&lines_of(&claude, &labels())), vec![("note", "Ответ остановлен", None)]);
    }

    #[test]
    fn a_long_text_goes_on_in_cont_lines() {
        let long = "я".repeat(MAX_TEXT * 2 + 5);
        let record = serde_json::json!({"type": "user", "message": {"content": long}}).to_string();
        let lines = lines_of(&record, &labels());
        assert_eq!(lines.iter().map(|l| (l.text.chars().count(), l.cont)).collect::<Vec<_>>(), vec![(MAX_TEXT, false), (MAX_TEXT, true), (5, true)]);
        // An empty tool result is still a line.
        let empty = r#"{"type":"user","message":{"content":[{"type":"tool_result","content":""}]}}"#;
        assert_eq!(kinds(&lines_of(empty, &labels())), vec![("result", "", None)]);
    }

    #[test]
    fn the_reader_reads_only_what_was_added_and_waits_for_a_whole_record() {
        let dir = std::env::temp_dir().join(format!("transcript-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("s.jsonl");
        let one = r#"{"type":"user","message":{"content":"one"}}"#;
        let two = r#"{"type":"user","message":{"content":"two"}}"#;
        std::fs::write(&path, format!("{one}\r\n{}", &two[..10])).unwrap();
        let mut reader = Reader::new(path.clone());
        assert!(reader.read(&labels()));
        assert_eq!(kinds(reader.lines()), vec![("user", "one", None)]);
        assert!(!reader.read(&labels()));
        std::fs::write(&path, format!("{one}\r\n{two}\n")).unwrap();
        assert!(reader.read(&labels()));
        assert_eq!(kinds(reader.lines()), vec![("user", "one", None), ("user", "two", None)]);
        assert_eq!(reader.rev(), std::fs::metadata(&path).unwrap().len() as i64);
        // Rewritten shorter: read again from the start.
        std::fs::write(&path, format!("{two}\n")).unwrap();
        reader.read(&labels());
        assert_eq!(kinds(reader.lines()), vec![("user", "two", None)]);
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn antigravity_s_transcript_reads_as_a_conversation() {
        let text = [
            r#"{"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"2026-12-26T18:55:22Z","content":"<USER_REQUEST>\nсделай тест\n</USER_REQUEST>\n<ADDITIONAL_METADATA>\nx\n</ADDITIONAL_METADATA>"}"#,
            r#"{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","created_at":"2026-12-26T18:55:23Z","content":"Запускаю","tool_calls":[{"name":"run_command","args":{"CommandLine":"npm test","toolSummary":"t"}}]}"#,
            r#"{"step_index":2,"source":"MODEL","type":"GENERIC","status":"DONE","content":"Created At: x\nCompleted At: y\nok"}"#,
            r#"{"step_index":3,"source":"MODEL","type":"GENERIC","status":"CANCELED","content":"Step was canceled"}"#,
            r#"{"step_index":4,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"inner"}"#,
        ]
        .join("\n");
        let lines = lines_of(&text, &labels());
        assert_eq!(lines.iter().map(|l| (l.kind, l.text.as_str())).collect::<Vec<_>>(), [(Kind::User, "сделай тест"), (Kind::Assistant, "Запускаю"), (Kind::Tool, "npm test"), (Kind::Result, "ok"), (Kind::Error, "Step was canceled")]);
        assert!(lines[0].at.is_some());
    }
}
