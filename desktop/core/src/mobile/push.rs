//! Pushes (protocol README «Push»; the Mac's `MobilePush.swift`): when a phone is neither on the LAN nor on the relay,
//! the hub seals a `push` message with its sending key and the relay hands the sealed part to Apple or Google under a
//! neutral text. Nobody between the two sees what it says.

use std::collections::HashSet;

use unicode_segmentation::UnicodeSegmentation;

use super::encoding::{ascii, hex, is_id, text_fits, unhex, Out, TEXT_MAX_BYTES};
use super::messages::{message, MessageType};
use super::pairing::{Direction, SessionKeys};
use super::{sodium, Refusal};

/// A push message fits the two smallest buckets, so the sealed part stays well under Apple's and Google's 4 KiB.
pub const PUSH_BUCKETS: [usize; 2] = [256, 1024];
pub const PUSH_MAX_MESSAGE_BYTES: usize = 1023;

/// `{p, n, c}`: what goes to the relay as `sealed`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SealedPush {
    pub p: String,
    pub n: String,
    pub c: String,
}

impl SealedPush {
    pub fn json(&self) -> Out {
        Out::object(vec![("p", Out::str(&self.p)), ("n", Out::str(&self.n)), ("c", Out::str(&self.c))])
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum PushKind {
    Approval,
    Waiting,
    Run,
    Limit,
    Stuck,
}

impl PushKind {
    pub fn as_str(self) -> &'static str {
        match self {
            PushKind::Approval => "approval",
            PushKind::Waiting => "waiting",
            PushKind::Run => "run",
            PushKind::Limit => "limit",
            PushKind::Stuck => "stuck",
        }
    }
}

/// The body of a `push` message (schema `body:push`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PushBody {
    pub kind: PushKind,
    pub title: String,
    pub text: String,
    /// The computer it is about (`computer.id` in the state).
    pub computer: String,
    /// A permission request's id: the notification gets «Разрешить / Отклонить». Random, never reused.
    pub request: Option<String>,
    pub session: Option<String>,
    pub run: Option<String>,
}

impl PushBody {
    /// What the push stands for, for `collapse`: a newer push about the same thing replaces the older one.
    pub fn subject(&self) -> &str {
        self.request.as_deref().or(self.run.as_deref()).or(self.session.as_deref()).unwrap_or(&self.computer)
    }
}

/// `"aihb1-push" ‖ pairing id`: its own label, so a push can never be taken for a frame or a frame for a push.
pub fn push_additional_data(pairing: &str) -> Vec<u8> {
    [b"aihb1-push".as_slice(), &unhex(pairing).unwrap_or_default()].concat()
}

/// `^[A-Za-z0-9-]{1,64}$` (schema `body:push`.request).
pub fn is_request_id(text: &str) -> bool {
    ascii(text, 1..=64, |c| c.is_ascii_alphanumeric() || c == b'-')
}

/// One line of at most `bytes` UTF-8 bytes, cut between characters as a person reads them.
pub fn one_line(text: &str, bytes: usize) -> String {
    let is_newline = |c: char| matches!(c, '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}');
    let joined: String = text.split(is_newline).filter(|part| !part.is_empty()).collect::<Vec<_>>().join(" ");
    let clean: String = joined.chars().filter(|c| (*c as u32) >= 0x20 && *c != '\u{7F}').collect();
    let mut line = String::new();
    for cluster in clean.graphemes(true) {
        if line.len() + cluster.len() > bytes {
            break;
        }
        line.push_str(cluster);
    }
    line.trim().to_owned()
}

fn first_characters(text: &str, count: usize) -> String {
    text.graphemes(true).take(count).collect()
}

/// The `push` message's bytes, `title` and `text` cut until it fits 1023 bytes. None when it can't be made valid.
pub fn push_message(body: &PushBody, id: Option<&str>, at: i64) -> Option<Vec<u8>> {
    if !is_id(&body.computer)
        || !body.request.as_deref().is_none_or(is_request_id)
        || !body.session.as_deref().is_none_or(is_id)
        || !body.run.as_deref().is_none_or(is_id)
    {
        return None;
    }
    let title = one_line(&body.title, TEXT_MAX_BYTES);
    if !text_fits(&title) {
        return None;
    }
    let mut text = first_characters(&one_line(&body.text, 800), 200);
    if text.trim().is_empty() {
        text = "…".into();
    }
    // One id for every try: the message is the same one, only shorter.
    let id = id.map(str::to_owned).unwrap_or_else(super::messages::new_message_id);
    loop {
        let mut fields = vec![("kind", Out::str(body.kind.as_str())), ("title", Out::str(&title)), ("text", Out::str(&text)), ("computer", Out::str(&body.computer))];
        if let Some(request) = &body.request {
            fields.push(("request", Out::str(request)));
        }
        if let Some(session) = &body.session {
            fields.push(("session", Out::str(session)));
        }
        if let Some(run) = &body.run {
            fields.push(("run", Out::str(run)));
        }
        let bytes = message(MessageType::Push.as_str(), Out::object(fields), Some(&id), None, at);
        if bytes.len() <= PUSH_MAX_MESSAGE_BYTES {
            return Some(bytes);
        }
        let count = text.graphemes(true).count();
        if count <= 1 {
            return None;
        }
        text = first_characters(&text, count.saturating_sub(20).max(1));
    }
}

/// The hub seals one push message (its bytes as given) with its sending key. `nonce` only for the vectors.
pub fn seal_push(keys: &SessionKeys, message: &[u8], nonce: Option<&[u8]>) -> Result<SealedPush, Refusal> {
    if keys.sends != Direction::HubToPhone {
        return Err(Refusal::Direction);
    }
    if message.len() > PUSH_MAX_MESSAGE_BYTES {
        return Err(Refusal::Size);
    }
    let nonce = nonce.map(<[u8]>::to_vec).unwrap_or_else(|| sodium::random(sodium::NONCE_BYTES));
    let size = PUSH_BUCKETS.iter().copied().find(|size| message.len() < *size).ok_or(Refusal::Shape)?;
    let padded = sodium::pad(message, size).filter(|padded| padded.len() == size).ok_or(Refusal::Shape)?;
    if nonce.len() != sodium::NONCE_BYTES {
        return Err(Refusal::Shape);
    }
    let sealed = sodium::aead_encrypt(&padded, &push_additional_data(&keys.pairing), &nonce, &keys.tx);
    Ok(SealedPush { p: keys.pairing.clone(), n: sodium::base64url(&nonce), c: sodium::base64url(&sealed) })
}

/// `collapse` (README «Push»): Apple and Google see it, so it is a keyed hash of what the push is about — opaque to
/// them, the same for the same thing in this pairing — never a request id, a project or a name.
pub fn push_collapse(keys: &SessionKeys, kind: PushKind, subject: &str) -> String {
    // A key of its own, derived from hub_tx, so the sealing key itself never keys anything else.
    let key = sodium::hash(32, b"aihb-collapse-key", Some(&keys.tx));
    hex(&sodium::hash(16, &[kind.as_str().as_bytes(), &[0], subject.as_bytes()].concat(), Some(&key)))
}

/// A `stuck` push's key: the alert's moment is in it, so the next quiet stretch of the same session pushes again.
pub fn stuck_push_key(session: &str, at: i64) -> String {
    format!("stuck|{session}|{at}")
}

/// What is worth a push now, keyed by what it is about (`approval|<request>`, `waiting|<session>`, `run|<run>`,
/// `limit|<window>|<reset>|<threshold>`, `stuck|<session>|<when>`); a key that wasn't there on the last look is a
/// push. The first look only learns what is there, so starting the app pushes nothing old.
#[derive(Debug, Default)]
pub struct PushWatch {
    known: Option<HashSet<String>>,
}

impl PushWatch {
    pub fn changes(&mut self, now: Vec<(String, PushBody)>) -> Vec<PushBody> {
        let keys: HashSet<String> = now.iter().map(|(key, _)| key.clone()).collect();
        let fresh = match &self.known {
            Some(known) => now.into_iter().filter(|(key, _)| !known.contains(key)).map(|(_, body)| body).collect(),
            None => Vec::new(),
        };
        self.known = Some(keys);
        fresh
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn keys() -> SessionKeys {
        SessionKeys { pairing: "85718097f94f6737d446520b4313ebb4".into(), tx: vec![7; 32], rx: vec![9; 32], sends: Direction::HubToPhone }
    }

    fn body(text: &str) -> PushBody {
        PushBody { kind: PushKind::Waiting, title: "Claude ждёт ответа — ClaudePult".into(), text: text.into(), computer: "C0FFEE00-0000-4000-8000-000000000001".into(), request: None, session: Some("6f1d0c4e-9d1b-4f43-8a52-1e4b2c3d4e5f".into()), run: None }
    }

    #[test]
    fn a_message_is_one_line_and_fits() {
        assert_eq!(one_line("  раз\r\n\r\nдва\tтри\u{7}  ", 100), "раз дватри");
        assert_eq!(one_line("привет", 5), "пр");
        // A family of four people is one character: it stays whole or goes.
        assert_eq!(one_line("a👨‍👩‍👧‍👦", 10), "a");
        let long = "длинный текст ".repeat(200);
        let bytes = push_message(&body(&long), Some("f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0"), 5).unwrap();
        assert!(bytes.len() <= PUSH_MAX_MESSAGE_BYTES);
        assert!(String::from_utf8(bytes).unwrap().contains("\"t\":\"push\""));
        let empty = String::from_utf8(push_message(&body(" \n "), None, 5).unwrap()).unwrap();
        assert!(empty.contains("\"text\":\"…\""), "{empty}");
        let mut wrong = body("x");
        wrong.request = Some("req 1".into());
        assert_eq!(push_message(&wrong, None, 5), None);
        wrong.request = None;
        wrong.computer = String::new();
        assert_eq!(push_message(&wrong, None, 5), None);
    }

    #[test]
    fn a_push_is_sealed_into_its_bucket() {
        let small = seal_push(&keys(), b"{}", None).unwrap();
        assert_eq!(sodium::from_base64url(&small.c).unwrap().len(), 256 + sodium::TAG_BYTES);
        let large = seal_push(&keys(), &[b'x'; 256], None).unwrap();
        assert_eq!(sodium::from_base64url(&large.c).unwrap().len(), 1024 + sodium::TAG_BYTES);
        assert_eq!(seal_push(&keys(), &[b'x'; 1024], None), Err(Refusal::Size));
        let mut phone = keys();
        phone.sends = Direction::PhoneToHub;
        assert_eq!(seal_push(&phone, b"{}", None), Err(Refusal::Direction));
        // Opens with the push label, not as a frame.
        let nonce = sodium::from_base64url(&small.n).unwrap();
        let padded = sodium::aead_decrypt(&sodium::from_base64url(&small.c).unwrap(), &push_additional_data(&small.p), &nonce, &keys().tx).unwrap();
        assert_eq!(sodium::unpad(&padded, 256).unwrap(), b"{}");
    }

    #[test]
    fn collapse_is_opaque_and_steady() {
        let one = push_collapse(&keys(), PushKind::Approval, "req-1");
        assert_eq!(one.len(), 32);
        assert_eq!(one, push_collapse(&keys(), PushKind::Approval, "req-1"));
        assert_ne!(one, push_collapse(&keys(), PushKind::Approval, "req-2"));
        assert_ne!(one, push_collapse(&keys(), PushKind::Run, "req-1"));
        assert!(!one.contains("req"));
    }

    #[test]
    fn only_what_is_new_is_pushed() {
        let mut watch = PushWatch::default();
        let item = |key: &str| (key.to_owned(), body(key));
        assert!(watch.changes(vec![item("waiting|a")]).is_empty(), "the first look only learns");
        assert!(watch.changes(vec![item("waiting|a")]).is_empty());
        let fresh = watch.changes(vec![item("waiting|a"), item("run|b")]);
        assert_eq!(fresh.iter().map(|b| b.text.as_str()).collect::<Vec<_>>(), ["run|b"]);
        assert!(watch.changes(vec![]).is_empty());
        assert_eq!(watch.changes(vec![item("waiting|a")]).len(), 1, "gone and back is new again");
        assert_eq!(stuck_push_key("s", 7), "stuck|s|7");
    }
}
