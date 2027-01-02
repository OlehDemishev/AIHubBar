//! This computer as the controller of another computer's hub (protocol README «Computers as controllers»,
//! SPEC-computers-relay; the Mac's `MobileLink.swift`): its `pair.request`, the check of `pair.accept`, and what it
//! keeps of each link.

use serde::{Deserialize, Serialize};

use super::encoding::{is_lower_hex, text_fits, Out, TEXT_MAX_BYTES};
use super::frame::ReplayWindow;
use super::messages::{Message, MessageType};
use super::pairing::{
    is_computer_id, phone_session_keys, proof, relay_id, rendezvous, request_hash, sas, Direction, KeyPair, PairingCode, Platform, SessionKeys,
    MAX_SEALED_REQUEST,
};
use super::store::{machine_id, FrameSession, FramedRecord, RecordStore};
use super::{sodium, Refusal};

/// What this computer says of itself in a `pair.request` and a `hello` as a controller.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ControllerInfo {
    /// Its one relay device id (the hub's `h` in its own codes).
    pub device: String,
    pub name: String,
    pub app: String,
    /// The computer id (`HubIdentity.computer`).
    pub computer: String,
    pub platform: Platform,
    pub model: String,
}

/// A controller's request for one code, before it is sent.
#[derive(Debug, Clone)]
pub struct OutgoingRequest {
    /// `{"rv", "sealed"}`, the first text message on the hub's LAN socket.
    pub text: String,
    pub rendezvous: String,
    /// base64url of the sealed bytes, for the relay's mailbox.
    pub sealed: String,
    /// What `pair.accept` must name.
    pub hash: String,
    /// This side's keys: it sends in direction 1.
    pub keys: SessionKeys,
    pub relay: String,
    /// The six digits the person compares with the hub's.
    pub digits: String,
}

/// Seals this computer's `pair.request` for a code with a fresh key pair (README «Keys»: never reused). It doesn't
/// offer to be seen back: `reverse` is left out.
pub fn controller_request(code: &PairingCode, me: &ControllerInfo, at: i64) -> Result<OutgoingRequest, Refusal> {
    let phone = KeyPair::generate();
    let body = Out::object(vec![
        ("v", Out::Integer(1)),
        ("t", Out::str("pair.request")),
        ("phone_key", Out::str(sodium::base64url(&phone.public_key))),
        ("device", Out::str(&me.device)),
        ("name", Out::str(cut_to_bytes(&me.name, TEXT_MAX_BYTES))),
        ("platform", Out::str(me.platform.as_str())),
        ("model", Out::str(cut_to_bytes(&me.model, TEXT_MAX_BYTES))),
        ("app", Out::str(cut_to_bytes(&me.app, TEXT_MAX_BYTES))),
        ("proof", Out::str(sodium::base64url(&proof(&code.secret, &phone.public_key)))),
        ("at", Out::Integer(at)),
        ("computer", Out::str(&me.computer)),
    ]);
    let sealed = sodium::seal(&body.bytes(), &code.hub_key).filter(|sealed| sealed.len() <= MAX_SEALED_REQUEST).ok_or(Refusal::Size)?;
    let keys = phone_session_keys(&phone, &code.hub_key, &code.secret)?;
    let (rv, text) = (rendezvous(&code.secret), sodium::base64url(&sealed));
    Ok(OutgoingRequest {
        text: Out::object(vec![("rv", Out::str(&rv)), ("sealed", Out::str(&text))]).text(),
        rendezvous: rv,
        sealed: text,
        hash: request_hash(&sealed),
        keys,
        relay: relay_id(&code.hub_key, &phone.public_key, &code.secret),
        digits: sas(&code.hub_key, &phone.public_key, &code.secret),
    })
}

/// At most `bytes` UTF-8 bytes, whole characters, not empty, no control characters (README «Text lengths»).
pub fn cut_to_bytes(text: &str, bytes: usize) -> String {
    let mut out = String::new();
    for character in text.trim().chars().filter(|c| !c.is_ascii_control()) {
        if out.len() + character.len_utf8() > bytes {
            break;
        }
        out.push(character);
    }
    if out.trim().is_empty() { "?".into() } else { out }
}

/// What `pair.accept` tells the controller.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PairAccept {
    pub hub: String,
    pub hub_name: String,
    pub computer: String,
    pub relay: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PairAnswer {
    Accepted(PairAccept),
    /// `pair.reject` with its reason.
    Rejected(String),
}

/// `pair.accept` for this controller's own request (`proof` when it names another), or `pair.reject`'s reason; None for
/// any other message.
pub fn pair_answer(message: &Message, request: &str) -> Result<Option<PairAnswer>, Refusal> {
    let text = |key: &str| message.b.get(key).and_then(|v| v.as_str());
    match message.t {
        MessageType::PairReject => Ok(Some(PairAnswer::Rejected(text("reason").unwrap_or_default().to_owned()))),
        MessageType::PairAccept => {
            let hub = text("hub").filter(|hub| is_lower_hex(hub, 16)).ok_or(Refusal::Shape)?;
            let hub_name = text("hub_name").filter(|name| text_fits(name)).ok_or(Refusal::Shape)?;
            let computer = text("computer").filter(|id| is_computer_id(id)).ok_or(Refusal::Shape)?;
            let relay = text("relay").filter(|relay| relay.len() <= 200).ok_or(Refusal::Shape)?;
            if text("request").ok_or(Refusal::Shape)? != request {
                return Err(Refusal::Proof);
            }
            Ok(Some(PairAnswer::Accepted(PairAccept { hub: hub.into(), hub_name: hub_name.into(), computer: computer.into(), relay: relay.into() })))
        }
        _ => Ok(None),
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinkedHub {
    pub device: String,
    pub name: String,
    pub computer: String,
}

/// One link: this computer as the controller of another computer's hub.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LinkRecord {
    pub pairing: String,
    /// Its address on the relay; only the two computers know it.
    #[serde(rename = "relayID")]
    pub relay_id: String,
    pub hub: LinkedHub,
    /// The hub's LAN addresses from its code, tried before the relay.
    pub lan: Vec<String>,
    /// The relay's base URL the hub named in `pair.accept`.
    pub relay: String,
    pub tx: String,
    pub rx: String,
    pub paired: i64,
    pub next: i64,
    pub window: ReplayWindow,
}

impl FramedRecord for LinkRecord {
    fn pairing(&self) -> &str {
        &self.pairing
    }

    fn keys(&self) -> Option<SessionKeys> {
        let key = |text: &str| sodium::from_base64url(text).filter(|key| key.len() == sodium::KEY_BYTES);
        is_lower_hex(&self.relay_id, 32).then_some(())?;
        Some(SessionKeys { pairing: self.pairing.clone(), tx: key(&self.tx)?, rx: key(&self.rx)?, sends: Direction::PhoneToHub })
    }

    fn next(&self) -> i64 {
        self.next
    }

    fn window(&self) -> &ReplayWindow {
        &self.window
    }

    fn set_next(&mut self, next: i64) {
        self.next = next;
    }

    fn set_window(&mut self, window: ReplayWindow) {
        self.window = window;
    }
}

pub type LinkStore = RecordStore<LinkRecord>;
pub type LinkSession = FrameSession<LinkRecord>;

impl LinkStore {
    /// Beside the hub's pairings, kept the same way.
    pub fn standard() -> LinkStore {
        LinkStore::new(super::folder().join("Links"), machine_id().unwrap_or_else(|| "unknown".into()))
    }
}
