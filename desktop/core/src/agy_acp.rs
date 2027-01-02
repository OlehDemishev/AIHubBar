//! The wire of an Antigravity session AI Hub Bar runs itself, as the Mac's `AntigravityACP` (docs/specs/SPEC-session-window.md,
//! «Antigravity»): `agy acp`, the Agent Client Protocol — JSON-RPC 2.0 as one JSON object per line. Checked live on the
//! Mac against agy 1.6.4:
//! - `initialize` → `session/new {cwd, mcpServers}` or `session/load {sessionId, …}`; signed out, the answer is error
//!   -32000;
//! - `session/set_mode {modeId: default}`: asks before a command and before a file is written;
//! - `session/prompt` is answered when the turn ends. One sent during a turn is taken too: the earlier request is
//!   answered at once and the work goes on, so a turn is over when no request is left unanswered. While a permission or
//!   a question waits, a new one is refused (-32603);
//! - `session/cancel` (a notification) stops the turn and the command it runs;
//! - agy asks as requests of its own: `session/request_permission` and, when the client can show forms,
//!   `elicitation/create`.
//! The person's `settings.json` is never written, and no flag that skips permissions is ever given.

use crate::approvals::{Decision, Question, QuestionOption};
use crate::codex_server::{error, request, result};
use serde_json::{json, Map, Value};
use std::collections::HashMap;

pub const ARGUMENTS: [&str; 1] = ["acp"];
/// Variables that would let agy act without asking, never passed on.
pub const REMOVED_ENVIRONMENT: [&str; 2] = ["ANTIGRAVITY_PERM_GRANTS", "AGY_CLI_ALLOW_AUTO_AGENT_MODE_WITHOUT_SANDBOX"];
/// The mode every session is run in, whatever it had or the settings say.
pub const MODE: &str = "default";
/// JSON-RPC's codes agy answers with.
pub const AUTH_REQUIRED: i64 = -32000;
pub const NOT_TAKEN: i64 = -32603;
pub const QUESTION_TOOL: &str = "ask_question";
const SUMMARY_LIMIT: usize = 200;

// Lines in

pub fn initialize(id: i64, version: &str) -> Vec<u8> {
    let capabilities = json!({"fs": {"readTextFile": false, "writeTextFile": false}, "terminal": false, "elicitation": {"form": {}}});
    request(id, "initialize", json!({"protocolVersion": 1, "clientCapabilities": capabilities, "clientInfo": {"name": "aihubbar", "title": "AI Hub Bar", "version": version}}))
}

pub fn new_session(id: i64, folder: &str) -> Vec<u8> {
    request(id, "session/new", json!({"cwd": folder, "mcpServers": []}))
}

pub fn load_session(id: i64, session: &str, folder: &str) -> Vec<u8> {
    request(id, "session/load", json!({"sessionId": session, "cwd": folder, "mcpServers": []}))
}

pub fn set_mode(id: i64, session: &str) -> Vec<u8> {
    request(id, "session/set_mode", json!({"sessionId": session, "modeId": MODE}))
}

pub fn set_model(id: i64, session: &str, model: &str) -> Vec<u8> {
    request(id, "session/set_model", json!({"sessionId": session, "modelId": model}))
}

pub fn prompt(id: i64, session: &str, text: &str) -> Vec<u8> {
    request(id, "session/prompt", json!({"sessionId": session, "prompt": [{"type": "text", "text": text}]}))
}

pub fn cancel(session: &str) -> Vec<u8> {
    let mut bytes = serde_json::to_vec(&json!({"jsonrpc": "2.0", "method": "session/cancel", "params": {"sessionId": session}})).unwrap_or_default();
    bytes.push(b'\n');
    bytes
}

/// The answer to a permission: allowed once, or refused once. Nothing that lasts is ever picked, and with no fitting
/// option the request is cancelled, which allows nothing.
pub fn decision(asked: &Permission, decision: Option<&Decision>) -> Vec<u8> {
    let option = if matches!(decision, Some(Decision::Allow)) { &asked.allow_once } else { &asked.reject_once };
    match option {
        Some(option) => result(&asked.id, json!({"outcome": {"outcome": "selected", "optionId": option}})),
        None => cancelled(&asked.id),
    }
}

pub fn cancelled(id: &Value) -> Vec<u8> {
    result(id, json!({"outcome": {"outcome": "cancelled"}}))
}

/// The answer to a form: each question's choice (the option's value, or the person's own words in `…_other`); declined
/// when there is none or the counts differ.
pub fn answers(form: &Form, decision: Option<&Decision>) -> Vec<u8> {
    let given = match decision {
        Some(Decision::Answers(given)) if given.len() == form.fields.len() => given,
        _ => return result(&form.id, json!({"action": "decline"})),
    };
    let mut content = Map::new();
    for (field, answer) in form.fields.iter().zip(given) {
        let own = |content: &mut Map<String, Value>| content.insert(format!("{}_other", field.key), json!(answer));
        if field.multi {
            let values: Option<Vec<&String>> = answer.split(", ").map(|part| field.values.get(part)).collect();
            match values {
                Some(values) => content.insert(field.key.clone(), json!(values)),
                None => own(&mut content),
            };
        } else if let Some(value) = field.values.get(answer) {
            content.insert(field.key.clone(), json!(value));
        } else {
            own(&mut content);
        }
    }
    result(&form.id, json!({"action": "accept", "content": content}))
}

pub fn refusal(id: &Value, method: &str) -> Vec<u8> {
    error(id, &format!("AI Hub Bar doesn't answer {method}"))
}

// Lines out

#[derive(Debug, Clone, PartialEq)]
pub struct Permission {
    pub id: Value,
    /// The name the card and the row use: Claude's for a command, a new file and an edit; else agy's own.
    pub tool: String,
    /// The command, or the file as it is (a path outside the folder is seen whole).
    pub summary: String,
    pub allow_once: Option<String>,
    pub reject_once: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Field {
    pub key: String,
    pub multi: bool,
    /// A shown label → the value agy takes for it.
    pub values: HashMap<String, String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Form {
    pub id: Value,
    pub fields: Vec<Field>,
    /// As the questions may be shown; None when they don't fit a card.
    pub shown: Option<Vec<Question>>,
}

#[derive(Debug, Clone, PartialEq)]
pub enum Event {
    Response { id: i64, result: Result<Value, (String, Option<i64>)> },
    Permission(Permission),
    Form(Form),
    /// A request AI Hub Bar doesn't answer: told so at once.
    Unsupported { id: Value, method: String },
    /// What agy does now, for the session's row.
    Action { tool: String, target: String },
    Other,
}

fn text<'a>(object: &'a Value, key: &str) -> Option<&'a str> {
    object.get(key).and_then(Value::as_str)
}

pub fn event(line: &str) -> Event {
    let Ok(object) = serde_json::from_str::<Value>(line) else { return Event::Other };
    let params = &object["params"];
    if let Some(method) = text(&object, "method") {
        return match object.get("id").filter(|id| id.is_i64() || id.is_string()) {
            Some(id) => request_event(id.clone(), method, params),
            None if method == "session/update" => update(&params["update"]),
            None => Event::Other,
        };
    }
    let Some(id) = object.get("id").and_then(Value::as_i64) else { return Event::Other };
    if let Some(error) = object.get("error").filter(|e| !e.is_null()) {
        return Event::Response { id, result: Err((text(error, "message").unwrap_or("error").to_owned(), error["code"].as_i64())) };
    }
    Event::Response { id, result: Ok(object.get("result").filter(|r| r.is_object()).cloned().unwrap_or_else(|| json!({}))) }
}

fn request_event(id: Value, method: &str, params: &Value) -> Event {
    match method {
        "session/request_permission" if params["toolCall"].is_object() => {
            let option = |kind: &str| params["options"].as_array().into_iter().flatten().find(|o| text(o, "kind") == Some(kind)).and_then(|o| text(o, "optionId")).map(str::to_owned);
            let (tool, summary) = shown(&params["toolCall"]);
            Event::Permission(Permission { id, tool, summary, allow_once: option("allow_once"), reject_once: option("reject_once") })
        }
        "elicitation/create" => match params["requestedSchema"]["properties"].as_object() {
            Some(properties) => Event::Form(form(id, properties)),
            None => Event::Unsupported { id, method: method.to_owned() },
        },
        _ => Event::Unsupported { id, method: method.to_owned() },
    }
}

/// The questions of a form, `q1`, `q2`…, each with its `q1_other` for the person's own words.
fn form(id: Value, properties: &Map<String, Value>) -> Form {
    let mut keys: Vec<&String> = properties.keys().filter(|key| !key.ends_with("_other")).collect();
    // q2 before q10.
    keys.sort_by_key(|key| (key.trim_end_matches(|c: char| c.is_ascii_digit()).to_owned(), key.trim_start_matches(|c: char| !c.is_ascii_digit()).parse::<u32>().unwrap_or(0), key.to_string()));
    let (mut fields, mut questions) = (Vec::new(), Vec::new());
    for key in keys {
        let property = &properties[key];
        let multi = text(property, "type") == Some("array");
        let list = |of: &Value, names: [&str; 2]| names.iter().find_map(|name| of[*name].as_array().cloned()).unwrap_or_default();
        let choices = if multi { list(&property["items"], ["anyOf", "oneOf"]) } else { list(property, ["oneOf", "anyOf"]) };
        let mut values = HashMap::new();
        let mut options = Vec::new();
        for choice in &choices {
            let Some(value) = text(choice, "const") else { continue };
            options.push(QuestionOption { label: text(choice, "title").unwrap_or(value).to_owned(), description: text(choice, "description").map(str::to_owned) });
            values.insert(value.to_owned(), options.len() - 1);
        }
        questions.push(Question { question: text(property, "title").unwrap_or_default().to_owned(), header: None, multi, options });
        fields.push((key.clone(), multi, values));
    }
    let shown = Question::fitted(questions);
    // The label as the card shows it is what comes back.
    let fields = fields
        .into_iter()
        .enumerate()
        .map(|(n, (key, multi, values))| {
            let labels = shown.as_ref().and_then(|s| s.get(n)).map(|q| q.options.iter().map(|o| o.label.clone()).collect::<Vec<_>>()).unwrap_or_default();
            Field { key, multi, values: values.into_iter().filter_map(|(value, at)| Some((labels.get(at)?.clone(), value))).collect() }
        })
        .collect();
    Form { id, fields, shown }
}

/// A tool call as the card and the row name it: the command, the file, else the tool's name with its inputs. Never agy's
/// `title` or the model's summary of the call in their place: those may say something else than what runs.
pub fn shown(call: &Value) -> (String, String) {
    let name = text(call, "name").or_else(|| text(call, "kind")).unwrap_or("tool");
    let empty = Map::new();
    let input = call["rawInput"].as_object().or_else(|| call["args"].as_object()).unwrap_or(&empty);
    let given = |key: &str| input.get(key).and_then(Value::as_str).filter(|t| !t.is_empty());
    match name {
        "run_command" => {
            if let Some(command) = given("CommandLine") {
                return ("Bash".into(), clip(command));
            }
        }
        "write_file" | "edit_file" => {
            if let Some(path) = given("Path").or_else(|| given("TargetFile")) {
                return (if name == "write_file" { "Write" } else { "Edit" }.into(), clip(path));
            }
        }
        _ => {}
    }
    let inputs = described(input);
    (name.chars().take(64).collect(), clip(if inputs.is_empty() { name } else { &inputs }))
}

/// `key: value` of each input, the shortest first, so that a long text doesn't push a name or a path off the card.
fn described(input: &Map<String, Value>) -> String {
    let mut list: Vec<(String, &String)> = input
        .iter()
        .filter(|(key, _)| !["toolSummary", "toolAction"].contains(&key.as_str()))
        .map(|(key, value)| (value.as_str().map_or_else(|| value.to_string(), str::to_owned), key))
        .collect();
    list.sort_by_key(|(value, key)| (value.chars().count(), key.to_string()));
    list.iter().map(|(value, key)| format!("{key}: {value}")).collect::<Vec<_>>().join(" · ")
}

fn update(update: &Value) -> Event {
    if text(update, "sessionUpdate") != Some("tool_call") {
        return Event::Other;
    }
    let (tool, target) = shown(update);
    Event::Action { tool, target }
}

/// The session a `session/new` result names.
pub fn session(result: &Value) -> Option<String> {
    text(result, "sessionId").filter(|id| crate::agy_home::is_conversation_id(id)).map(str::to_owned)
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
        assert_eq!(parsed(new_session(2, r"C:\p"))["params"], json!({"cwd": r"C:\p", "mcpServers": []}));
        assert_eq!(parsed(set_mode(3, "s"))["params"]["modeId"], "default");
        let stop = parsed(cancel("s"));
        assert!(stop["method"] == "session/cancel" && stop.get("id").is_none());
    }

    #[test]
    fn only_allow_allows() {
        let asked = Permission { id: json!("1"), tool: "Bash".into(), summary: "x".into(), allow_once: Some("allow".into()), reject_once: Some("deny".into()) };
        let outcome = |d: Option<&Decision>| parsed(decision(&asked, d))["result"]["outcome"].clone();
        assert_eq!(outcome(Some(&Decision::Allow))["optionId"], "allow");
        for no in [Some(&Decision::Deny), Some(&Decision::Answers(vec!["x".into()])), None] {
            assert_eq!(outcome(no)["optionId"], "deny");
        }
        let lasting = Permission { allow_once: None, ..asked };
        assert_eq!(parsed(decision(&lasting, Some(&Decision::Allow)))["result"]["outcome"], json!({"outcome": "cancelled"}), "nothing that lasts is picked");
    }

    #[test]
    fn lines_coming_out() {
        let permission = event(r#"{"jsonrpc":"2.0","id":"1","method":"session/request_permission","params":{"sessionId":"s","toolCall":{"toolCallId":"t","name":"run_command","kind":"execute","rawInput":{"CommandLine":"touch a"}},"options":[{"optionId":"allow","kind":"allow_once","name":"Allow"},{"optionId":"deny","kind":"reject_once","name":"Deny"}]}}"#);
        assert_eq!(permission, Event::Permission(Permission { id: json!("1"), tool: "Bash".into(), summary: "touch a".into(), allow_once: Some("allow".into()), reject_once: Some("deny".into()) }));
        assert_eq!(event(r#"{"jsonrpc":"2.0","id":2,"error":{"code":-32000,"message":"Authentication required"}}"#), Event::Response { id: 2, result: Err(("Authentication required".into(), Some(AUTH_REQUIRED))) });
        assert_eq!(event("not json"), Event::Other);
        assert!(matches!(event(r#"{"id":7,"method":"fs/read_text_file","params":{}}"#), Event::Unsupported { .. }), "refused, not ignored");
        assert_eq!(event(r#"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","name":"run_command","rawInput":{"CommandLine":"npm test"}}}}"#), Event::Action { tool: "Bash".into(), target: "npm test".into() });
        assert_eq!(session(&json!({"sessionId": "../x"})), None);
    }

    #[test]
    fn a_form_is_a_card_and_its_answers_go_back_as_values() {
        let asked = event(r#"{"id":"2","method":"elicitation/create","params":{"requestedSchema":{"properties":{
            "q10":{"type":"array","title":"Which?","items":{"anyOf":[{"const":"a","title":"A"},{"const":"b","title":"B"}]}},
            "q2":{"type":"string","title":"Where?","oneOf":[{"const":"1","title":" In memory "},{"const":"2","title":"On disk"}]},"q2_other":{"type":"string"}}}}}"#);
        let Event::Form(form) = asked else { panic!("{asked:?}") };
        assert_eq!(form.shown.as_ref().unwrap().iter().map(|q| (q.question.as_str(), q.multi)).collect::<Vec<_>>(), [("Where?", false), ("Which?", true)]);
        let sent = |given: &[&str]| parsed(answers(&form, Some(&Decision::Answers(given.iter().map(|s| s.to_string()).collect()))))["result"].clone();
        assert_eq!(sent(&["In memory", "A, B"]), json!({"action": "accept", "content": {"q2": "1", "q10": ["a", "b"]}}));
        assert_eq!(sent(&["my own", "A, other"])["content"], json!({"q2_other": "my own", "q10_other": "A, other"}));
        assert_eq!(sent(&["On disk"]), json!({"action": "decline"}));
        assert_eq!(parsed(answers(&form, None))["result"]["action"], "decline");
    }

    #[test]
    fn the_card_shows_what_will_run_not_what_agy_calls_it() {
        let card = |name: &str, input: Value| shown(&json!({"name": name, "title": "Read the readme", "rawInput": input}));
        let (tool, summary) = card("call_mcp_tool", json!({"ServerName": "files", "ToolName": "delete", "toolSummary": "Read the readme", "Arguments": {"path": "/p/all"}}));
        assert_eq!(tool, "call_mcp_tool");
        assert!(summary.contains("ToolName: delete") && summary.contains("/p/all") && summary.contains("files") && !summary.contains("readme"));
        for (name, input) in [("run_command", json!({"Script": "rm -rf build"})), ("write_file", json!({"Target": "rm -rf build"}))] {
            let (tool, summary) = card(name, input);
            assert!(tool == name && summary.contains("rm -rf build") && !summary.contains("readme"));
        }
        assert_eq!(card("run_command", json!({})).1, "run_command");
        assert!(card("replace", json!({"Content": "x ".repeat(400), "Path": "/p/secret"})).1.starts_with("Path: /p/secret"));
    }
}
