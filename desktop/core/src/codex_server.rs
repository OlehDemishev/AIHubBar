//! The wire of a Codex session AI Hub Bar runs itself (docs/specs/SPEC-remote-sessions.md stage 2), as the Mac's
//! `CodexAppServer`: `codex app-server`, JSON-RPC 2.0 as one JSON object per line over stdin / stdout.
//! - `initialize {clientInfo}` → the `initialized` notification → `thread/start {cwd}` or `thread/resume {threadId}`,
//!   whose result's `thread` has `id` and `path` (the rollout file, written from the first message on);
//! - `turn/start {threadId, input: [{type: text, text}]}` sends a message; `turn/started` / `turn/completed` carry
//!   `turn.id` and `turn.status`; `turn/interrupt {threadId, turnId}` stops the answer, the thread stays;
//! - Codex asks as requests of its own: `item/commandExecution/requestApproval` (`command`),
//!   `item/fileChange/requestApproval` (the files are in the `fileChange` item started before it), answered
//!   `{decision: accept | decline}`; `item/tool/requestUserInput` (`questions[]`: `id`, `header`, `question`,
//!   `options[]` of `label` and `description`), answered `{answers: {id: {answers: [text]}}}`; any other request is
//!   answered with an error, so Codex doesn't wait for good.
//!
//! It runs with `--disable hooks`: AI Hub Bar writes the session's row itself (`hosted_row`), and the person's Codex
//! hooks — which would open a second approval card — stay out of it.

use crate::approvals::{Decision, Question, QuestionOption};
use serde_json::{json, Map, Value};

pub const ARGUMENTS: [&str; 3] = ["app-server", "--disable", "hooks"];

/// The tool names the hooks and the cards use for Codex's actions.
pub const COMMAND_TOOL: &str = "Bash";
pub const PATCH_TOOL: &str = "apply_patch";
pub const QUESTION_TOOL: &str = "request_user_input";

/// The hook's limit for a card's summary.
const SUMMARY_LIMIT: usize = 200;

// Lines in

fn line(value: Value) -> Vec<u8> {
    let mut bytes = serde_json::to_vec(&value).unwrap_or_default();
    bytes.push(b'\n');
    bytes
}

pub fn request(id: i64, method: &str, params: Value) -> Vec<u8> {
    line(json!({"jsonrpc": "2.0", "id": id, "method": method, "params": params}))
}

pub fn notification(method: &str) -> Vec<u8> {
    line(json!({"jsonrpc": "2.0", "method": method}))
}

/// `id` as the other side sent it (a number or a string), given back as it came.
pub fn result(id: &Value, result: Value) -> Vec<u8> {
    line(json!({"jsonrpc": "2.0", "id": id, "result": result}))
}

pub fn error(id: &Value, message: &str) -> Vec<u8> {
    line(json!({"jsonrpc": "2.0", "id": id, "error": {"code": -32601, "message": message}}))
}

pub fn initialize(id: i64, version: &str) -> Vec<u8> {
    request(id, "initialize", json!({"clientInfo": {"name": "aihubbar", "title": "AI Hub Bar", "version": version}}))
}

pub fn thread_start(id: i64, folder: &str) -> Vec<u8> {
    request(id, "thread/start", json!({"cwd": folder}))
}

pub fn thread_resume(id: i64, thread: &str, folder: &str) -> Vec<u8> {
    request(id, "thread/resume", json!({"threadId": thread, "cwd": folder}))
}

pub fn turn_start(id: i64, thread: &str, text: &str) -> Vec<u8> {
    request(id, "turn/start", json!({"threadId": thread, "input": [{"type": "text", "text": text}]}))
}

pub fn turn_interrupt(id: i64, thread: &str, turn: &str) -> Vec<u8> {
    request(id, "turn/interrupt", json!({"threadId": thread, "turnId": turn}))
}

/// The answer to an approval: allowed once, or declined (Codex goes on with the turn). A question's answers or no
/// answer in time decline it too.
pub fn decision(id: &Value, decision: Option<&Decision>) -> Vec<u8> {
    let allow = matches!(decision, Some(Decision::Allow));
    result(id, json!({"decision": if allow { "accept" } else { "decline" }}))
}

/// The answer to `requestUserInput`: each question's id with its answer; an empty map when the person declined or the
/// counts differ, and Codex goes on without them.
pub fn answers(id: &Value, ids: &[String], decision: Option<&Decision>) -> Vec<u8> {
    let mut map = Map::new();
    if let Some(Decision::Answers(answers)) = decision {
        if answers.len() == ids.len() {
            for (question, answer) in ids.iter().zip(answers) {
                map.insert(question.clone(), json!({"answers": [answer]}));
            }
        }
    }
    result(id, json!({"answers": map}))
}

// Lines out

#[derive(Debug, Clone, PartialEq)]
pub struct Approval {
    pub id: Value,
    pub tool: String,
    /// The command, or (for a file change) its reason: the files come from the item (`Event::Files`).
    pub summary: String,
    pub item: String,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Questions {
    pub id: Value,
    /// Codex's ids of the questions, in order: the answers go back under them.
    pub ids: Vec<String>,
    /// As they may be shown; None when they don't fit a card (`Question::fitted`).
    pub shown: Option<Vec<Question>>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    /// The answer to one of our requests: its result, or the error's message.
    Response { id: i64, result: Result<Value, String> },
    Approval(Approval),
    Questions(Questions),
    /// A request AI Hub Bar doesn't answer (MCP elicitation, a dynamic tool, sign-in): told so at once.
    Unsupported { id: Value, method: String },
    TurnStarted(String),
    /// The answer ended: done, stopped or failed.
    TurnEnded { turn: String, failed: bool },
    /// What Codex is doing now, for the session's row.
    Action { tool: String, target: String },
    /// A file change's item and its files, for the approval card that may follow.
    Files { item: String, paths: Vec<String> },
    Other,
}

fn text<'a>(object: &'a Value, key: &str) -> Option<&'a str> {
    object.get(key).and_then(Value::as_str)
}

pub fn event(line: &str) -> Event {
    let Ok(object) = serde_json::from_str::<Value>(line) else { return Event::Other };
    let params = object.get("params").cloned().unwrap_or_else(|| json!({}));
    if let Some(method) = text(&object, "method") {
        return match object.get("id").filter(|id| id.is_i64() || id.is_string()) {
            Some(id) => request_event(id.clone(), method, &params),
            None => notification_event(method, &params),
        };
    }
    let Some(id) = object.get("id").and_then(Value::as_i64) else { return Event::Other };
    if let Some(error) = object.get("error") {
        return Event::Response { id, result: Err(text(error, "message").unwrap_or("error").to_owned()) };
    }
    Event::Response { id, result: Ok(object.get("result").filter(|r| r.is_object()).cloned().unwrap_or_else(|| json!({}))) }
}

fn request_event(id: Value, method: &str, params: &Value) -> Event {
    let item = text(params, "itemId").unwrap_or_default().to_owned();
    match method {
        "item/commandExecution/requestApproval" => {
            let command = text(params, "command").or_else(|| text(params, "reason")).unwrap_or_default();
            Event::Approval(Approval { id, tool: COMMAND_TOOL.into(), summary: clip(command), item })
        }
        "item/fileChange/requestApproval" => Event::Approval(Approval { id, tool: PATCH_TOOL.into(), summary: clip(text(params, "reason").unwrap_or_default()), item }),
        "item/tool/requestUserInput" => {
            let list = params.get("questions").and_then(Value::as_array).cloned().unwrap_or_default();
            let ids: Vec<String> = list.iter().map(|q| text(q, "id").unwrap_or_default().to_owned()).collect();
            let questions = list
                .iter()
                .map(|q| Question {
                    question: text(q, "question").unwrap_or_default().to_owned(),
                    header: text(q, "header").map(str::to_owned),
                    multi: false,
                    options: q
                        .get("options")
                        .and_then(Value::as_array)
                        .map(|options| options.iter().filter_map(|o| Some(QuestionOption { label: text(o, "label")?.to_owned(), description: text(o, "description").map(str::to_owned) })).collect())
                        .unwrap_or_default(),
                })
                .collect();
            let shown = if ids.iter().any(String::is_empty) { None } else { Question::fitted(questions) };
            Event::Questions(Questions { id, ids, shown })
        }
        _ => Event::Unsupported { id, method: method.to_owned() },
    }
}

fn notification_event(method: &str, params: &Value) -> Event {
    match method {
        "turn/started" => params.get("turn").and_then(|t| text(t, "id")).map_or(Event::Other, |id| Event::TurnStarted(id.to_owned())),
        "turn/completed" => {
            let Some(turn) = params.get("turn") else { return Event::Other };
            let Some(id) = text(turn, "id") else { return Event::Other };
            Event::TurnEnded { turn: id.to_owned(), failed: text(turn, "status") == Some("failed") }
        }
        "item/started" => {
            let Some(item) = params.get("item") else { return Event::Other };
            match text(item, "type") {
                Some("commandExecution") => Event::Action { tool: COMMAND_TOOL.into(), target: clip(text(item, "command").unwrap_or_default()) },
                Some("fileChange") => {
                    let paths = item.get("changes").and_then(Value::as_array).map(|c| c.iter().filter_map(|c| text(c, "path").map(str::to_owned)).collect()).unwrap_or_default();
                    Event::Files { item: text(item, "id").unwrap_or_default().to_owned(), paths }
                }
                Some("mcpToolCall") => Event::Action { tool: text(item, "tool").unwrap_or("mcp").to_owned(), target: text(item, "server").unwrap_or_default().to_owned() },
                Some("webSearch") => Event::Action { tool: "WebSearch".into(), target: clip(text(item, "query").unwrap_or_default()) },
                _ => Event::Other,
            }
        }
        _ => Event::Other,
    }
}

/// The thread a `thread/start` or `thread/resume` result names: its id and its rollout file, once there is one.
pub fn thread(result: &Value) -> Option<(String, Option<String>)> {
    let thread = result.get("thread")?;
    let id = text(thread, "id").filter(|id| !id.is_empty())?;
    Some((id.to_owned(), text(thread, "path").map(str::to_owned)))
}

/// The turn a `turn/start` result names.
pub fn turn(result: &Value) -> Option<String> {
    result.get("turn").and_then(|t| text(t, "id")).map(str::to_owned)
}

/// The files of a change, as the card shows them: the names, the first few.
pub fn files_summary(paths: &[String]) -> String {
    let names: Vec<String> = paths.iter().map(|p| p.rsplit(['/', '\\']).next().unwrap_or(p).to_owned()).collect();
    let shown = names.iter().take(3).cloned().collect::<Vec<_>>().join(", ");
    clip(&if names.len() > 3 { format!("{shown} +{}", names.len() - 3) } else { shown })
}

fn clip(text: &str) -> String {
    text.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(SUMMARY_LIMIT).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parsed(bytes: Vec<u8>) -> Value {
        assert_eq!(bytes.last(), Some(&b'\n'));
        serde_json::from_slice(&bytes).unwrap()
    }

    #[test]
    fn lines_going_in() {
        assert_eq!(parsed(initialize(1, "0.9"))["params"]["clientInfo"]["name"], "aihubbar");
        assert_eq!(parsed(notification("initialized")), json!({"jsonrpc": "2.0", "method": "initialized"}));
        assert_eq!(parsed(thread_resume(2, "t1", r"C:\p"))["params"], json!({"threadId": "t1", "cwd": r"C:\p"}));
        assert_eq!(parsed(turn_start(3, "t1", "hi"))["params"], json!({"threadId": "t1", "input": [{"type": "text", "text": "hi"}]}));
        assert_eq!(parsed(turn_interrupt(4, "t1", "u1"))["method"], "turn/interrupt");
        let id = json!("r-7");
        assert_eq!(parsed(decision(&id, Some(&Decision::Allow))), json!({"jsonrpc": "2.0", "id": "r-7", "result": {"decision": "accept"}}));
        assert_eq!(parsed(decision(&json!(5), Some(&Decision::Deny)))["result"]["decision"], "decline");
        assert_eq!(parsed(decision(&json!(5), None))["result"]["decision"], "decline");
        let ids = vec!["q1".to_owned(), "q2".to_owned()];
        assert_eq!(parsed(answers(&json!(6), &ids, Some(&Decision::Answers(vec!["A".into(), "B".into()]))))["result"], json!({"answers": {"q1": {"answers": ["A"]}, "q2": {"answers": ["B"]}}}));
        assert_eq!(parsed(answers(&json!(6), &ids, Some(&Decision::Answers(vec!["A".into()]))))["result"], json!({"answers": {}}));
        assert_eq!(parsed(answers(&json!(6), &ids, Some(&Decision::Deny)))["result"], json!({"answers": {}}));
        assert_eq!(parsed(error(&json!(8), "no"))["error"]["code"], -32601);
    }

    #[test]
    fn lines_coming_out() {
        assert_eq!(event(r#"{"id":1,"result":{"thread":{"id":"t1","path":"C:\\r.jsonl"}}}"#), Event::Response { id: 1, result: Ok(json!({"thread": {"id": "t1", "path": "C:\\r.jsonl"}})) });
        assert_eq!(event(r#"{"id":2,"error":{"code":1,"message":"bad"}}"#), Event::Response { id: 2, result: Err("bad".into()) });
        assert_eq!(thread(&json!({"thread": {"id": "t1", "path": "x.jsonl"}})), Some(("t1".into(), Some("x.jsonl".into()))));
        assert_eq!(thread(&json!({"thread": {"id": ""}})), None);
        assert_eq!(turn(&json!({"turn": {"id": "u1"}})).as_deref(), Some("u1"));

        let asked = event(r#"{"id":"a","method":"item/commandExecution/requestApproval","params":{"itemId":"i1","command":"npm   test"}}"#);
        assert_eq!(asked, Event::Approval(Approval { id: json!("a"), tool: COMMAND_TOOL.into(), summary: "npm test".into(), item: "i1".into() }));
        let patch = event(r#"{"id":9,"method":"item/fileChange/requestApproval","params":{"itemId":"i2"}}"#);
        assert!(matches!(patch, Event::Approval(Approval { ref tool, .. }) if tool == PATCH_TOOL));
        let questions = event(r#"{"id":10,"method":"item/tool/requestUserInput","params":{"questions":[{"id":"q1","header":"H","question":"Which?","options":[{"label":"A","description":"a"},{"label":"B"}]}]}}"#);
        let Event::Questions(questions) = questions else { panic!("{questions:?}") };
        assert_eq!(questions.ids, ["q1"]);
        assert_eq!(questions.shown.as_ref().map(|q| (q[0].question.as_str(), q[0].options.len(), q[0].multi)), Some(("Which?", 2, false)));
        let unnamed = event(r#"{"id":11,"method":"item/tool/requestUserInput","params":{"questions":[{"question":"Which?","options":[{"label":"A"},{"label":"B"}]}]}}"#);
        assert!(matches!(unnamed, Event::Questions(Questions { shown: None, .. })), "a question without an id can't be answered");
        assert_eq!(event(r#"{"id":12,"method":"mcpServer/elicitation/request","params":{}}"#), Event::Unsupported { id: json!(12), method: "mcpServer/elicitation/request".into() });

        assert_eq!(event(r#"{"method":"turn/started","params":{"turn":{"id":"u1"}}}"#), Event::TurnStarted("u1".into()));
        assert_eq!(event(r#"{"method":"turn/completed","params":{"turn":{"id":"u1","status":"failed"}}}"#), Event::TurnEnded { turn: "u1".into(), failed: true });
        assert_eq!(event(r#"{"method":"turn/completed","params":{"turn":{"id":"u1","status":"interrupted"}}}"#), Event::TurnEnded { turn: "u1".into(), failed: false });
        assert_eq!(event(r#"{"method":"item/started","params":{"item":{"type":"commandExecution","command":"ls -la"}}}"#), Event::Action { tool: "Bash".into(), target: "ls -la".into() });
        assert_eq!(
            event(r#"{"method":"item/started","params":{"item":{"type":"fileChange","id":"i2","changes":[{"path":"C:\\p\\a.rs"},{"path":"b/c.rs"}]}}}"#),
            Event::Files { item: "i2".into(), paths: vec!["C:\\p\\a.rs".into(), "b/c.rs".into()] }
        );
        assert_eq!(event(r#"{"method":"item/completed","params":{}}"#), Event::Other);
        assert_eq!(event("not json"), Event::Other);
        assert_eq!(files_summary(&["C:\\p\\a.rs".into(), "b/c.rs".into(), "d".into(), "e".into(), "f".into()]), "a.rs, c.rs, d +2");
    }
}
