//! The hub's side of every pairing over whatever carries the frames (protocol README «Pairing», «Same network»; the
//! Mac's `MobileHub.swift`): pairing requests and the press, frames opened through each pairing's window, `hello`,
//! `sync`, commands checked for time, rate and shape before the handler sees them, `unpair`.

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::encoding::{parse_json, Out};
use super::frame::ReplayWindow;
use super::messages::{
    check_command_time, expired_reply, hub_command, message, pair_accept, pair_reject, unknown_reply, Envelope, HubCommand, Message, MessageType,
    PairAcceptBody, RejectReason,
};
use super::pairing::{hub_session_keys, KeyPair, OpenCode, PairRequest, Platform};
use super::push::{push_collapse, push_message, seal_push, PushBody};
use super::relay::{RelayRegistration, RelayRoute, RelayTarget};
use super::store::{PairingRecord, PairingSession, PairingStore, Phone};
use super::{sodium, Failure, Refusal};

/// One connection the hub talks over: a LAN WebSocket or a pairing's socket on the relay. Text messages only.
pub trait Connection: Send + Sync {
    /// Tells this connection apart from the others while it is open.
    fn id(&self) -> u64;
    fn send(&self, text: String);
    fn close(&self, code: u16, reason: &str);
    /// A pairing's socket on the relay, not one on the LAN.
    fn is_relay(&self) -> bool {
        false
    }
}

/// An id for a connection that isn't a LAN socket (those count from 1): the relay's lines and the mailbox.
pub fn next_connection_id() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1 << 40);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

/// A pairing request that came through the relay's mailbox (README «Pairing through the relay»): there is no socket to
/// answer on. `pair.accept` goes on the pairing's relay socket after the press; a refusal goes nowhere.
struct Mailbox(u64);

impl Connection for Mailbox {
    fn id(&self) -> u64 {
        self.0
    }

    fn send(&self, _text: String) {}

    fn close(&self, _code: u16, _reason: &str) {}
}

/// Close codes from the hub (README «Same network»).
pub mod close {
    pub const UNPAIRED: u16 = 4000;
    pub const OTHER_PAIRING: u16 = 4001;
    pub const NOT_TEXT: u16 = 4002;
    pub const PAIRING_REFUSED: u16 = 4003;
    pub const UNKNOWN_PAIRING: u16 = 4004;
}

/// Who this hub is: its relay device id (16 hex), the computer's id, its long-term key pair.
#[derive(Debug, Clone)]
pub struct HubIdentity {
    pub device: String,
    pub computer: String,
    pub keys: KeyPair,
}

/// What can change while the app runs.
#[derive(Debug, Clone)]
pub struct HubInfo {
    pub name: String,
    pub relay: String,
    pub app: String,
    /// `windows` or `linux`, as `hello` says it.
    pub platform: String,
}

/// A phone's request waiting for «Привязать» here.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingPairing {
    pub name: String,
    pub platform: Platform,
    pub model: String,
    /// Six digits.
    pub digits: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HubEvent {
    /// A request to show with its six digits, or none any more.
    Pending(Option<PendingPairing>),
    /// A second request for one code: «Кто-то ещё пытается привязаться — сделайте новый код».
    Conflict,
    Paired(PairingRecord),
    /// After the press, the pairing could not be made: through the relay only, and the relay refused or was away.
    Failed(RelayRegistration),
    Unpaired(String),
    /// Pairings dropped because their file could not be trusted.
    Lost(Vec<String>),
}

/// What the rest of the app answers: the state and the commands.
pub trait HubHandler: Send {
    /// The body of `state`: `{rev, c}`.
    fn state(&self, pairing: &PairingRecord) -> Out;
    /// The answer to a command (`reply`, `run.log`, `economics`); None when there is none.
    fn answer(&self, command: &HubCommand, message: &Message, pairing: &PairingRecord) -> Option<(MessageType, Out)>;
    /// A `patch` body when something changed since the last state; None by default.
    fn patch(&self) -> Option<Out> {
        None
    }
    /// What happened since the last look that a phone away from the computer should hear about (README «Push»).
    fn pushes(&self) -> Vec<PushBody> {
        Vec::new()
    }
}

/// Until the app's data is wired in: this computer alone, nothing to act on.
pub struct BasicHandler {
    pub computer: String,
    pub name: String,
}

impl HubHandler for BasicHandler {
    fn state(&self, _pairing: &PairingRecord) -> Out {
        Out::object(vec![
            ("rev", Out::Integer(0)),
            (
                "c",
                Out::object(vec![
                    (
                        "computers",
                        Out::Array(vec![Out::object(vec![
                            ("id", Out::str(&self.computer)),
                            ("name", Out::str(&self.name)),
                            ("via", Out::str("self")),
                            ("online", Out::Bool(true)),
                        ])]),
                    ),
                    ("sessions", Out::Array(vec![])),
                    ("requests", Out::Array(vec![])),
                    ("runs", Out::Array(vec![])),
                    ("limits", Out::Array(vec![])),
                    ("hub", Out::Array(vec![Out::object(vec![("id", Out::str("hub")), ("tasks_allowed", Out::Bool(false))])])),
                ]),
            ),
        ])
    }

    fn answer(&self, _command: &HubCommand, _message: &Message, _pairing: &PairingRecord) -> Option<(MessageType, Out)> {
        Some((MessageType::Reply, error_body("not_allowed")))
    }
}

fn error_body(code: &str) -> Out {
    Out::object(vec![("ok", Out::Bool(false)), ("error", Out::object(vec![("code", Out::str(code))]))])
}

/// Commands a pairing may send in a minute.
pub const COMMANDS_PER_MINUTE: usize = 30;
/// Every message of a paired phone, commands or not: a `sync` rebuilds the state and `run.log` reads a whole log, so a
/// phone app gone wrong must not be able to ask without end.
pub const MESSAGES_PER_MINUTE: usize = 240;

/// Whether one more is within `limit` a minute for this pairing; counted if so.
fn allow(all: &mut HashMap<String, Vec<i64>>, pairing: &str, at: i64, limit: usize) -> bool {
    let times = all.entry(pairing.to_owned()).or_default();
    times.retain(|t| at - t < 60);
    if times.len() >= limit {
        return false;
    }
    times.push(at);
    true
}

type Clock = Box<dyn Fn() -> i64 + Send>;
type Events = Box<dyn Fn(HubEvent) + Send>;

struct Waiting {
    request: PairRequest,
    connection: Arc<dyn Connection>,
    mailbox: bool,
}

/// «Привязать» pressed and the pairing written: what is left is the relay (asked without the hub locked) and
/// `pair.accept`.
pub struct PendingAccept {
    record: PairingRecord,
    request: PairRequest,
    connection: Arc<dyn Connection>,
    via_mailbox: bool,
    relay: Option<(Arc<dyn RelayRoute>, RelayTarget)>,
}

/// How long «Привязать» on the LAN waits for the relay before `pair.accept` (README «Relay»: an unreachable relay
/// doesn't hold the LAN up; the registration goes on in the background).
pub const RELAY_WAIT: Duration = Duration::from_secs(3);

/// The person's answer to the waiting request: «Привязать» or not. After «Привязать» the pairing is registered on the
/// relay before `pair.accept` goes out on any route (README «Relay»): on the LAN the hub answers even when the relay
/// is away; a request from the mailbox needs the relay. The hub is not locked while the relay is asked.
pub fn decide(hub: &Arc<Mutex<Hub>>, accept: bool, relay_wait: Duration) {
    let Some(pending) = hub.lock().unwrap().decide_begin(accept) else { return };
    let (registered, line) = match &pending.relay {
        Some((relay, target)) if pending.via_mailbox => {
            // The relay is the only route, so its answer is waited for.
            let registered = relay.register(target);
            let line = if registered == RelayRegistration::Registered { relay.connect(target) } else { None };
            (registered, line)
        }
        Some((relay, target)) => {
            let (sender, receiver) = std::sync::mpsc::channel();
            let (asked, about) = (relay.clone(), target.clone());
            std::thread::spawn(move || {
                let _ = sender.send(asked.register(&about));
            });
            let registered = receiver.recv_timeout(relay_wait).unwrap_or(RelayRegistration::Unreachable);
            if !matches!(registered, RelayRegistration::Taken | RelayRegistration::Full) {
                relay.open(target);
            }
            (registered, None)
        }
        None => (RelayRegistration::Unreachable, None),
    };
    hub.lock().unwrap().decide_finish(pending, registered, line);
}

struct Bound {
    connection: Arc<dyn Connection>,
    pairing: String,
}

/// The hub. Not thread-safe by itself: the server keeps it behind a mutex, as the Mac keeps it in an actor.
pub struct Hub {
    identity: HubIdentity,
    store: PairingStore,
    handler: Box<dyn HubHandler>,
    info: HubInfo,
    now: Clock,
    events: Events,
    sessions: HashMap<String, PairingSession>,
    bound: HashMap<u64, Bound>,
    code: Option<OpenCode>,
    pending: Option<Waiting>,
    command_times: HashMap<String, Vec<i64>>,
    message_times: HashMap<String, Vec<i64>>,
    relay: Option<Arc<dyn RelayRoute>>,
}

impl Hub {
    pub fn new(identity: HubIdentity, store: PairingStore, handler: Box<dyn HubHandler>, info: HubInfo, now: Clock, events: Events) -> Hub {
        let loaded = store.load_all();
        let mut sessions = HashMap::new();
        for record in loaded.records {
            let pairing = record.pairing.clone();
            if let Some(session) = PairingSession::new(record, Some(store.clone())) {
                sessions.insert(pairing, session);
            }
        }
        if !loaded.lost.is_empty() {
            eprintln!("Mobile: {} pairing(s) dropped, their files could not be trusted", loaded.lost.len());
            events(HubEvent::Lost(loaded.lost));
        }
        Hub { identity, store, handler, info, now, events, sessions, bound: HashMap::new(), code: None, pending: None, command_times: HashMap::new(), message_times: HashMap::new(), relay: None }
    }

    /// The real clock.
    pub fn system_clock() -> Clock {
        Box::new(|| chrono::Utc::now().timestamp())
    }

    pub fn pairings(&self) -> Vec<PairingRecord> {
        let mut list: Vec<PairingRecord> = self.sessions.values().map(|s| s.record().clone()).collect();
        list.sort_by_key(|r| r.paired);
        list
    }

    /// Whether anything needs the server: an open code or a pairing.
    pub fn is_needed(&self) -> bool {
        self.code.is_some() || !self.sessions.is_empty()
    }

    pub fn update(&mut self, info: HubInfo) {
        self.info = info;
    }

    /// The relay to use from now on (None: the LAN only); every kept pairing gets its socket there.
    pub fn attach_relay(&mut self, relay: Option<Arc<dyn RelayRoute>>) {
        self.relay = relay;
        let Some(relay) = &self.relay else { return };
        for target in self.sessions.values().filter_map(|s| RelayTarget::of(s.record())) {
            relay.open(&target);
        }
    }

    /// The relay took a new device id for this computer (its id was taken there): every new code carries it.
    pub fn set_device(&mut self, device: &str) {
        self.identity.device = device.to_owned();
    }

    /// The open code's rendezvous mailbox, read while the code is open — also while a request waits for the press, so
    /// a second one there is a `conflict` as on the LAN.
    pub fn open_rendezvous(&self) -> Option<String> {
        self.code.as_ref().filter(|code| !code.dead() && code.expires >= (self.now)()).map(OpenCode::rendezvous)
    }

    /// A pairing request read from the relay's mailbox.
    pub fn mailbox_request(&mut self, sealed: &str) {
        let mailbox: Arc<dyn Connection> = Arc::new(Mailbox(next_connection_id()));
        self.pair_request(sealed, &mailbox, true);
    }

    // Pairing

    /// A new code (any earlier one and its waiting request are dropped); returns what the QR code says.
    pub fn new_code(&mut self, lan: &[String]) -> Result<String, Refusal> {
        self.drop_pending();
        let (code, url) = OpenCode::make(&self.identity.device, self.identity.keys.clone(), &self.info.name, &self.info.relay, lan, (self.now)())?;
        self.code = Some(code);
        Ok(url)
    }

    pub fn cancel_code(&mut self) {
        self.drop_pending();
        self.code = None;
    }

    /// The person's answer, where there is no relay to wait for (the LAN only; the tests). With a relay `decide`
    /// above is the one to call: this one doesn't wait for it.
    pub fn decide(&mut self, accept: bool) {
        let Some(pending) = self.decide_begin(accept) else { return };
        if let (Some((relay, target)), false) = (&pending.relay, pending.via_mailbox) {
            relay.open(target);
        }
        self.decide_finish(pending, RelayRegistration::Unreachable, None);
    }

    /// The press: a refusal is answered at once; «Привязать» writes the pairing and returns what is left to do.
    pub fn decide_begin(&mut self, accept: bool) -> Option<PendingAccept> {
        let (Some(waiting), Some(open)) = (self.pending.take(), self.code.clone()) else { return None };
        (self.events)(HubEvent::Pending(None));
        if !accept {
            self.reject(&waiting.request, RejectReason::Declined, &open.secret, &*waiting.connection);
            // «Отклонить» ends the code: the same request sent again must not bring the question back.
            self.code = None;
            return None;
        }
        let keys = open.session_keys(&waiting.request).ok()?;
        let request = &waiting.request;
        let record = PairingRecord {
            pairing: keys.pairing.clone(),
            phone: Phone {
                device: request.device.clone(),
                name: request.name.clone(),
                platform: request.platform.as_str().into(),
                model: request.model.clone(),
                app: request.app.clone(),
            },
            phone_key: sodium::base64url(&request.phone_key),
            tx: sodium::base64url(&keys.tx),
            rx: sodium::base64url(&keys.rx),
            paired: (self.now)(),
            next: 0,
            window: ReplayWindow::default(),
            relay: Some(open.relay_id(request)),
            push: None,
        };
        if let Err(error) = self.store.save(&record) {
            eprintln!("Mobile: the pairing with {} could not be written: {error}", request.name);
            self.reject(request, RejectReason::Busy, &open.secret, &*waiting.connection);
            return None;
        }
        let session = PairingSession::new(record.clone(), Some(self.store.clone()))?;
        self.sessions.insert(record.pairing.clone(), session);
        self.code = None;
        let relay = self.relay.clone().zip(RelayTarget::of(&record));
        Some(PendingAccept { record, request: waiting.request, connection: waiting.connection, via_mailbox: waiting.mailbox, relay })
    }

    /// `pair.accept` on the route the request came by — for the mailbox, on the pairing's relay socket (`line`); a
    /// mailbox pairing the relay did not take is dropped.
    pub fn decide_finish(&mut self, pending: PendingAccept, registered: RelayRegistration, line: Option<Arc<dyn Connection>>) {
        let PendingAccept { record, request, connection, via_mailbox, .. } = pending;
        let line = if via_mailbox {
            match line.filter(|_| registered == RelayRegistration::Registered) {
                Some(line) => line,
                None => {
                    eprintln!("Mobile: pairing with {} through the relay failed: {registered:?}", request.name);
                    self.forget(&record.pairing, false);
                    (self.events)(HubEvent::Failed(if registered == RelayRegistration::Registered { RelayRegistration::Unreachable } else { registered }));
                    return;
                }
            }
        } else {
            connection
        };
        // Unpaired while the relay answered.
        if !self.sessions.contains_key(&record.pairing) {
            return;
        }
        self.bound.insert(line.id(), Bound { connection: line.clone(), pairing: record.pairing.clone() });
        let accept = pair_accept(
            &PairAcceptBody { hub: &self.identity.device, hub_name: &self.info.name, computer: &self.identity.computer, relay: &self.info.relay, request: &request.hash },
            None,
            (self.now)(),
        );
        self.send_bytes(&accept, &record.pairing, Some(vec![line]));
        eprintln!("Mobile: paired with {}{}", request.name, if via_mailbox { " through the relay" } else { "" });
        (self.events)(HubEvent::Paired(record));
    }

    fn drop_pending(&mut self) {
        if let (Some(waiting), Some(open)) = (self.pending.take(), self.code.clone()) {
            self.reject(&waiting.request, RejectReason::Expired, &open.secret, &*waiting.connection);
            (self.events)(HubEvent::Pending(None));
        }
    }

    fn pair_request(&mut self, sealed: &str, connection: &Arc<dyn Connection>, mailbox: bool) {
        let now = (self.now)();
        let Some(mut open) = self.code.clone() else {
            connection.close(close::PAIRING_REFUSED, "no open code");
            return;
        };
        let offered = open.offer(sealed, now);
        if offered.as_ref().is_ok_and(|request| request.platform.is_computer()) {
            // Another computer links to the Mac only for now (SPEC-computers-relay; this hub has no controller side
            // and no «и наоборот» yet): refused, the code stays as it was for a phone.
            connection.close(close::PAIRING_REFUSED, Refusal::Shape.code());
            return;
        }
        self.code = Some(open.clone());
        let request = match offered {
            Ok(request) => request,
            Err(Refusal::Conflict) => {
                // Both are answered and dropped; the person makes a new code.
                if let Ok(second) = super::pairing::open_pair_request(sealed, &self.identity.keys, &open.secret, open.expires, now) {
                    self.reject(&second, RejectReason::Conflict, &open.secret, &**connection);
                }
                if let Some(waiting) = self.pending.take() {
                    self.reject(&waiting.request, RejectReason::Conflict, &open.secret, &*waiting.connection);
                    (self.events)(HubEvent::Pending(None));
                }
                connection.close(close::PAIRING_REFUSED, Refusal::Conflict.code());
                (self.events)(HubEvent::Conflict);
                return;
            }
            Err(refusal) => {
                connection.close(close::PAIRING_REFUSED, refusal.code());
                return;
            }
        };
        let is_new = self.pending.as_ref().map(|w| &w.request) != Some(&request);
        let digits = open.sas(&request);
        self.pending = Some(Waiting { request: request.clone(), connection: connection.clone(), mailbox });
        if is_new {
            (self.events)(HubEvent::Pending(Some(PendingPairing { name: request.name, platform: request.platform, model: request.model, digits })));
        }
    }

    /// `pair.reject` sealed with the keys of a pairing that is not kept.
    fn reject(&self, request: &PairRequest, reason: RejectReason, secret: &[u8], connection: &dyn Connection) {
        let Ok(keys) = hub_session_keys(&self.identity.keys, &request.phone_key, secret) else { return };
        let record = PairingRecord {
            pairing: keys.pairing.clone(),
            phone: Phone { device: String::new(), name: String::new(), platform: String::new(), model: String::new(), app: String::new() },
            phone_key: String::new(),
            tx: sodium::base64url(&keys.tx),
            rx: sodium::base64url(&keys.rx),
            paired: 0,
            next: 0,
            window: ReplayWindow::default(),
            relay: None,
            push: None,
        };
        let Some(mut session) = PairingSession::new(record, None) else { return };
        if let Ok(frame) = session.seal(&pair_reject(reason, None, (self.now)())) {
            connection.send(frame);
        }
    }

    // Unpairing

    /// Removes a pairing here: the phone is told and its sockets closed.
    pub fn unpair(&mut self, pairing: &str) {
        let bytes = message(MessageType::Unpair.as_str(), Out::object(vec![]), None, None, (self.now)());
        self.send_bytes(&bytes, pairing, None);
        self.forget(pairing, true);
    }

    /// Everything of a pairing goes: here, and on the relay (which closes the phone's socket there with 4000).
    /// `announce` false: a pairing that was never finished, dropped without an event.
    fn forget(&mut self, pairing: &str, announce: bool) {
        let target = self.sessions.get(pairing).and_then(|s| RelayTarget::of(s.record()));
        let ids: Vec<u64> = self.bound.iter().filter(|(_, b)| b.pairing == pairing).map(|(id, _)| *id).collect();
        for id in ids {
            if let Some(bound) = self.bound.remove(&id) {
                // The relay's line is closed by the relay client, after a sealed `unpair` on it has left.
                if !bound.connection.is_relay() {
                    bound.connection.close(close::UNPAIRED, "unpaired");
                }
            }
        }
        self.sessions.remove(pairing);
        self.command_times.remove(pairing);
        self.message_times.remove(pairing);
        self.store.remove(pairing);
        if let (Some(relay), Some(target)) = (&self.relay, target) {
            relay.disconnect(&target.relay);
        }
        if announce {
            eprintln!("Mobile: unpaired {}", &pairing[..pairing.len().min(8)]);
            (self.events)(HubEvent::Unpaired(pairing.to_owned()));
        } else {
            eprintln!("Mobile: pairing {} dropped", &pairing[..pairing.len().min(8)]);
        }
    }

    // Connections

    pub fn closed(&mut self, connection: &dyn Connection) {
        self.bound.remove(&connection.id());
        if self.pending.as_ref().is_some_and(|w| w.connection.id() == connection.id()) {
            self.pending = None;
            (self.events)(HubEvent::Pending(None));
        }
    }

    /// One text message from a connection.
    pub fn received(&mut self, text: &[u8], connection: &Arc<dyn Connection>) {
        let Some(object) = parse_json(text).ok().and_then(|v| v.as_object().cloned()) else {
            connection.close(close::NOT_TEXT, "not JSON");
            return;
        };
        let key = connection.id();
        if !self.bound.contains_key(&key) && object.get("p").is_none() && object.get("rv").and_then(|v| v.as_str()).is_some() {
            if let Some(sealed) = object.get("sealed").and_then(|v| v.as_str()) {
                self.pair_request(sealed, connection, false);
                return;
            }
        }
        let pairing = object.get("p").and_then(|v| v.as_str()).unwrap_or_default().to_owned();
        if self.bound.get(&key).is_some_and(|b| b.pairing != pairing) {
            connection.close(close::OTHER_PAIRING, "another pairing");
            return;
        }
        let Some(session) = self.sessions.get_mut(&pairing) else {
            connection.close(close::UNKNOWN_PAIRING, "unknown pairing");
            return;
        };
        let envelope = match session.open(text) {
            Ok(envelope) => envelope,
            // A refused frame is dropped without an answer; one whose window could not be written is not acted on.
            Err(Failure::Refused(_)) => return,
            Err(Failure::Store(error)) => {
                eprintln!("Mobile: a frame's window could not be written: {error}");
                return;
            }
        };
        self.bound.insert(key, Bound { connection: connection.clone(), pairing: pairing.clone() });
        // Past the limit nothing is answered, not even a refusal: an answer is work too.
        let at = (self.now)();
        if !allow(&mut self.message_times, &pairing, at, MESSAGES_PER_MINUTE) {
            return;
        }
        match envelope {
            Envelope::Unknown { id, .. } => {
                let reply = unknown_reply(&id, None, (self.now)());
                self.send_bytes(&reply, &pairing, Some(vec![connection.clone()]));
            }
            Envelope::Known(message) => self.handle(&message, &pairing, connection),
        }
    }

    fn handle(&mut self, message: &Message, pairing: &str, connection: &Arc<dyn Connection>) {
        let Ok(command) = hub_command(message) else {
            self.reply_error("invalid", message, pairing, connection);
            return;
        };
        if matches!(command, HubCommand::NotForHub(_)) {
            return;
        }
        let now = (self.now)();
        if check_command_time(message, now).is_err() {
            self.send_bytes(&expired_reply(&message.id, None, now), pairing, Some(vec![connection.clone()]));
            return;
        }
        if message.t.is_command() && !self.allow_command(pairing) {
            self.reply_error("rate_limited", message, pairing, connection);
            return;
        }
        let answer = match &command {
            HubCommand::Hello(_) => Some((MessageType::Hello, self.hello_body())),
            HubCommand::Sync { .. } => self.sessions.get(pairing).map(|s| (MessageType::State, self.handler.state(s.record()))),
            HubCommand::Unpair => {
                self.forget(pairing, true);
                return;
            }
            // Only a hub that answered `pair.accept {reverse: true}` takes an offer, and this one never does.
            HubCommand::LinkOffer { .. } => Some((MessageType::Reply, error_body("not_allowed"))),
            // Kept with the pairing here, since the hub is the one that pushes.
            HubCommand::PushPrefs { events, quiet } => {
                let prefs = super::store::PushPrefs { events: events.iter().cloned().collect(), quiet: *quiet };
                let ok = match self.sessions.get_mut(pairing).map(|s| s.set_push(prefs)) {
                    Some(Ok(())) => true,
                    Some(Err(error)) => {
                        eprintln!("Mobile: push settings could not be written: {error}");
                        false
                    }
                    None => false,
                };
                Some((MessageType::Reply, if ok { Out::object(vec![("ok", Out::Bool(true))]) } else { error_body("failed") }))
            }
            _ => self.sessions.get(pairing).and_then(|s| self.handler.answer(&command, message, s.record())),
        };
        if let Some((t, body)) = answer {
            let bytes = super::messages::message(t.as_str(), body, None, Some(&message.id), now);
            self.send_bytes(&bytes, pairing, Some(vec![connection.clone()]));
        }
    }

    fn allow_command(&mut self, pairing: &str) -> bool {
        let at = (self.now)();
        allow(&mut self.command_times, pairing, at, COMMANDS_PER_MINUTE)
    }

    fn hello_body(&self) -> Out {
        Out::object(vec![
            ("device", Out::str(&self.identity.device)),
            ("name", Out::str(&self.info.name)),
            ("role", Out::str("hub")),
            ("platform", Out::str(&self.info.platform)),
            ("app", Out::str(&self.info.app)),
            ("protocols", Out::Array(vec![Out::Integer(1)])),
            ("computer", Out::str(&self.identity.computer)),
            ("pro", Out::Bool(false)),
            ("main_capable", Out::Bool(true)),
        ])
    }

    fn reply_error(&mut self, code: &str, message: &Message, pairing: &str, connection: &Arc<dyn Connection>) {
        let bytes = super::messages::message(MessageType::Reply.as_str(), error_body(code), None, Some(&message.id), (self.now)());
        self.send_bytes(&bytes, pairing, Some(vec![connection.clone()]));
    }

    // Pushes

    /// A push to every phone that is neither on the LAN nor on the relay now (README «Push»), sealed for its pairing,
    /// unless that phone's `push.prefs` switched the kind off or it is in its quiet hours.
    pub fn push(&mut self, body: &PushBody) {
        let Some(relay) = self.relay.clone() else { return };
        let now = (self.now)();
        let hour = {
            use chrono::{TimeZone, Timelike};
            chrono::Local.timestamp_opt(now, 0).single().map_or(12, |at| i64::from(at.hour()))
        };
        let on_lan: HashSet<&str> = self.bound.values().filter(|b| !b.connection.is_relay()).map(|b| b.pairing.as_str()).collect();
        let mut away: Vec<&PairingSession> = self
            .sessions
            .values()
            .filter(|s| !on_lan.contains(s.record().pairing.as_str()))
            .filter(|s| s.record().push.as_ref().is_none_or(|prefs| prefs.allows(body.kind.as_str(), hour)))
            .collect();
        away.sort_by(|a, b| a.record().pairing.cmp(&b.record().pairing));
        for session in away {
            let Some(target) = RelayTarget::of(session.record()) else { continue };
            if relay.is_phone_online(&target.relay) {
                continue;
            }
            let Some(sealed) = push_message(body, None, now).and_then(|message| seal_push(&session.keys, &message, None).ok()) else { continue };
            relay.push(&target.relay, body.kind, push_collapse(&session.keys, body.kind, body.subject()), sealed);
        }
    }

    // Sending

    /// Whether pushes can go anywhere: a relay is set.
    pub fn has_relay(&self) -> bool {
        self.relay.is_some()
    }

    /// Whether any phone is connected now (patches are worth making).
    pub fn has_connections(&self) -> bool {
        !self.bound.is_empty()
    }

    /// The handler, for the patches the server's clock asks it for.
    pub fn handler(&self) -> &dyn HubHandler {
        &*self.handler
    }

    /// A message to every connected phone of every pairing (`patch`).
    pub fn broadcast(&mut self, t: MessageType, body: Out) {
        let mut pairings: Vec<String> = self.bound.values().map(|b| b.pairing.clone()).collect();
        pairings.sort();
        pairings.dedup();
        for pairing in pairings {
            self.send(t, body.clone(), &pairing);
        }
    }

    /// A message to the pairing's live connections (`patch`, a push of state).
    pub fn send(&mut self, t: MessageType, body: Out, pairing: &str) {
        let bytes = message(t.as_str(), body, None, None, (self.now)());
        self.send_bytes(&bytes, pairing, None);
    }

    fn send_bytes(&mut self, bytes: &[u8], pairing: &str, connections: Option<Vec<Arc<dyn Connection>>>) {
        let targets = connections
            .unwrap_or_else(|| self.bound.values().filter(|b| b.pairing == pairing).map(|b| b.connection.clone()).collect());
        let Some(session) = self.sessions.get_mut(pairing) else { return };
        // One frame per connection: a counter is never sent twice.
        for connection in targets {
            match session.seal(bytes) {
                Ok(frame) => connection.send(frame),
                Err(error) => {
                    eprintln!("Mobile: a frame's counter could not be written: {error}");
                    return;
                }
            }
        }
    }
}
