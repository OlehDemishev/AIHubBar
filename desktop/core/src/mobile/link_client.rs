//! This computer's links to other computers' hubs (protocol README «Computers as controllers»; the Mac's
//! `MobileLinkClient.swift`): pairing with a code as a controller, each link's connection kept open (the hub's
//! addresses in this network first, then the relay), the hub's state and patches, requests answered by `re`, `unpair`
//! from either side. A thread per link. Everything that waits says so; the events come with nothing locked.

use std::collections::{BTreeMap, HashMap};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender, TryRecvError};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use serde_json::Value;

use super::encoding::{safe_integer, Out};
use super::frame::ReplayWindow;
use super::hub::close;
use super::link::{controller_request, cut_to_bytes, pair_answer, ControllerInfo, LinkRecord, LinkSession, LinkStore, LinkedHub, OutgoingRequest, PairAnswer};
use super::messages::{message, new_message_id, Envelope, Message, MessageType};
use super::pairing::{is_relay_url, parse_pairing_url, PairingCode, CODE_LIFETIME};
use super::relay::{open_lan_socket, relay_notice, DownPause, Outage, RelayApi, RelayAuth, RelaySocket, SocketRead, PRO_REQUIRED};
use super::sodium;

/// Why two computers were not linked.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LinkFailure {
    /// Not a pairing code at all.
    BadCode,
    Expired,
    /// The code is this computer's own.
    Itself,
    /// Neither an address in this network nor the relay answered.
    Unreachable,
    /// The code names another relay than this computer's.
    OtherRelay,
    /// `pair.reject` with its reason, or the hub closed the socket on the request.
    Refused(String),
    Timeout,
    /// The person closed the window.
    Cancelled,
    Failed,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Route {
    Lan,
    Relay,
}

/// What this side knows of one hub, from its `state` and `patch` frames.
#[derive(Debug, Clone, PartialEq, Default)]
pub struct HubState {
    pub rev: Option<i64>,
    /// Collection → item id → the item.
    pub collections: HashMap<String, BTreeMap<String, Value>>,
    /// The hub answers now: on its socket in this network, or present on the relay.
    pub online: bool,
    pub route: Option<Route>,
    /// The last state or patch, in seconds since 1970.
    pub last_seen: Option<i64>,
}

impl HubState {
    pub fn items(&self, collection: &str) -> impl Iterator<Item = &Value> {
        self.collections.get(collection).into_iter().flat_map(BTreeMap::values)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub enum LinkEvent {
    /// A link's state changed (its items, online or not).
    Changed(String),
    Linked(LinkRecord),
    Unpaired(String),
    /// Links dropped because their file could not be trusted.
    Lost(Vec<String>),
}

/// The waits, shorter in the tests.
#[derive(Debug, Clone, Copy)]
pub struct Timing {
    /// How long an address in this network gets to answer before the next one.
    pub lan_wait: Duration,
    /// How often the network is tried again while a link is on the relay's socket.
    pub lan_retry: Duration,
    pub ping_every: Duration,
    pub ping_wait: Duration,
    pub pair_wait: Duration,
    /// The first pause between tries, doubling up to thirty times as long.
    pub retry: Duration,
    /// How long the relay is left out after it closed a link's socket with 4402 (Pro).
    pub pro_pause: Duration,
    pub down_pause: DownPause,
    /// A moment for the sealed `unpair` to leave before the pairing on the relay goes.
    pub unpair_pause: Duration,
}

impl Default for Timing {
    fn default() -> Timing {
        Timing {
            lan_wait: Duration::from_secs(3),
            lan_retry: Duration::from_secs(20),
            ping_every: Duration::from_secs(15),
            ping_wait: Duration::from_secs(5),
            pair_wait: Duration::from_secs(CODE_LIFETIME as u64),
            retry: Duration::from_secs(1),
            pro_pause: Duration::from_secs(10 * 60),
            down_pause: DownPause { first: Duration::from_secs(2 * 60), cap: Duration::from_secs(15 * 60), recheck: Duration::from_secs(30) },
            unpair_pause: Duration::from_secs(1),
        }
    }
}

pub struct LinkOptions {
    pub store: LinkStore,
    pub api: Arc<dyn RelayApi>,
    pub me: Box<dyn Fn() -> Option<ControllerInfo> + Send + Sync>,
    /// May wait for the relay (this computer's registration there).
    pub auth: Box<dyn Fn() -> Option<RelayAuth> + Send + Sync>,
    /// Seconds since 1970.
    pub now: Box<dyn Fn() -> i64 + Send + Sync>,
    pub timing: Timing,
    pub events: Box<dyn Fn(LinkEvent) + Send + Sync>,
}

enum Order {
    Send(String),
    Close,
}

#[derive(Default)]
struct State {
    sessions: HashMap<String, LinkSession>,
    states: HashMap<String, HubState>,
    /// The open socket of each link, as its thread takes orders, with the socket's number.
    sockets: HashMap<String, (u64, Sender<Order>)>,
    /// Requests out: message id → the link and who waits.
    waiting: HashMap<String, (String, Sender<Message>)>,
    /// Links with a thread that keeps them connected.
    kept: Vec<String>,
    relay_paused: HashMap<String, Instant>,
    stopped: bool,
}

struct Inner {
    options: LinkOptions,
    state: Mutex<State>,
    outage: Outage,
}

/// A handle; the links live as long as any, or until `stop`.
#[derive(Clone)]
pub struct LinkClient(Arc<Inner>);

type Line = (Box<dyn RelaySocket>, Route);

impl LinkClient {
    /// Reads the kept links; `start` connects them.
    pub fn new(options: LinkOptions) -> LinkClient {
        let loaded = options.store.load_all();
        let mut state = State::default();
        for record in loaded.records {
            let pairing = record.pairing.clone();
            if let Some(session) = LinkSession::new(record, Some(options.store.clone())) {
                state.sessions.insert(pairing, session);
            }
        }
        if !loaded.lost.is_empty() {
            eprintln!("Links: {} dropped, their files could not be trusted", loaded.lost.len());
            (options.events)(LinkEvent::Lost(loaded.lost));
        }
        LinkClient(Arc::new(Inner { options, state: Mutex::new(state), outage: Outage::default() }))
    }

    pub fn links(&self) -> Vec<LinkRecord> {
        let mut links: Vec<LinkRecord> = self.0.lock().sessions.values().map(|s| s.record().clone()).collect();
        links.sort_by_key(|link| link.paired);
        links
    }

    pub fn state(&self, pairing: &str) -> Option<HubState> {
        self.0.lock().states.get(pairing).cloned()
    }

    /// Every kept link gets its connection. Doesn't wait.
    pub fn start(&self) {
        let pairings: Vec<String> = self.0.lock().sessions.keys().cloned().collect();
        for pairing in pairings {
            self.0.connect(&pairing);
        }
    }

    /// Every connection closed (the app stops, or the links are switched off); the links are kept.
    pub fn stop(&self) {
        let mut state = self.0.lock();
        state.stopped = true;
        for (_, socket) in state.sockets.values() {
            let _ = socket.send(Order::Close);
        }
        state.waiting.clear();
    }

    /// Pairs with the hub of a code as its controller; waits for the person there. `digits` gets the six digits once the
    /// request went out: the person compares them with the other computer's and presses «Привязать» there.
    pub fn pair(&self, url: &str, digits: &dyn Fn(&str), cancelled: &AtomicBool) -> Result<LinkRecord, LinkFailure> {
        self.0.pair(url, digits, cancelled)
    }

    /// Removes a link here: the hub is told, and the link goes on the relay. Doesn't wait.
    pub fn unpair(&self, pairing: &str) {
        let inner = self.0.clone();
        let Some(record) = inner.lock().sessions.get(pairing).map(|s| s.record().clone()) else { return };
        {
            let mut state = inner.lock();
            let bytes = message(MessageType::Unpair.as_str(), Out::object(vec![]), None, None, (inner.options.now)());
            state.send(pairing, &bytes);
        }
        inner.forget(pairing);
        (inner.options.events)(LinkEvent::Unpaired(pairing.to_owned()));
        std::thread::spawn(move || {
            std::thread::sleep(inner.options.timing.unpair_pause);
            if let Some(auth) = (inner.options.auth)().filter(|auth| auth.url == record.relay) {
                inner.options.api.remove_pairing(&auth, &record.relay_id);
            }
        });
    }

    /// A request to the hub and its answer (`reply`, or the request's own type: `session.log`, `files.list`…); None when
    /// the hub isn't connected or didn't answer in `timeout`. Waits.
    pub fn request(&self, t: MessageType, body: Out, pairing: &str, timeout: Duration) -> Option<Message> {
        let (id, (answer, answered)) = (new_message_id(), channel());
        {
            let mut state = self.0.lock();
            let bytes = message(t.as_str(), body, Some(&id), None, (self.0.options.now)());
            if !state.send(pairing, &bytes) {
                return None;
            }
            state.waiting.insert(id.clone(), (pairing.to_owned(), answer));
        }
        let reply = answered.recv_timeout(timeout).ok();
        self.0.lock().waiting.remove(&id);
        reply
    }

    /// «Разрешить» / «Отклонить» on a request of the hub: whether the hub took it. Waits.
    pub fn answer(&self, request: &str, allow: bool, answers: Option<&[String]>, pairing: &str) -> bool {
        let mut body = vec![("id", Out::str(request)), ("allow", Out::Bool(allow))];
        if let Some(answers) = answers {
            body.push(("answers", Out::Array(answers.iter().map(Out::str).collect())));
        }
        self.request(MessageType::ApprovalAnswer, Out::object(body), pairing, Duration::from_secs(10)).is_some_and(|reply| is_ok(&reply))
    }
}

/// `reply {ok: true}`.
pub fn is_ok(reply: &Message) -> bool {
    reply.b.get("ok").and_then(Value::as_bool) == Some(true)
}

impl State {
    /// Seals and hands over; false when the link isn't connected or its counter could not be written.
    fn send(&mut self, pairing: &str, bytes: &[u8]) -> bool {
        let (Some((_, socket)), Some(session)) = (self.sockets.get(pairing), self.sessions.get_mut(pairing)) else { return false };
        match session.seal(bytes) {
            Ok(frame) => socket.send(Order::Send(frame)).is_ok(),
            Err(error) => {
                eprintln!("Links: a frame was not sent: {error}");
                false
            }
        }
    }
}

impl Inner {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }

    fn record(&self, pairing: &str) -> Option<LinkRecord> {
        let state = self.lock();
        (!state.stopped).then(|| state.sessions.get(pairing).map(|s| s.record().clone()))?
    }

    fn update(&self, pairing: &str, change: impl FnOnce(&mut HubState)) {
        {
            let mut state = self.lock();
            if !state.sessions.contains_key(pairing) {
                return;
            }
            let current = state.states.entry(pairing.to_owned()).or_default();
            let before = current.clone();
            change(current);
            if *current == before {
                return;
            }
        }
        (self.options.events)(LinkEvent::Changed(pairing.to_owned()));
    }

    /// The link is gone here: its file, its state, its socket.
    fn forget(&self, pairing: &str) {
        let mut state = self.lock();
        state.sessions.remove(pairing);
        state.states.remove(pairing);
        state.relay_paused.remove(pairing);
        self.options.store.remove(pairing);
        if let Some((_, socket)) = state.sockets.remove(pairing) {
            let _ = socket.send(Order::Close);
        }
        state.waiting.retain(|_, (of, _)| of != pairing);
    }

    // Pairing

    fn pair(self: &Arc<Self>, url: &str, digits: &dyn Fn(&str), cancelled: &AtomicBool) -> Result<LinkRecord, LinkFailure> {
        let (options, now) = (&self.options, (self.options.now)());
        let code = parse_pairing_url(url.trim()).map_err(|_| LinkFailure::BadCode)?;
        if code.expires < now {
            return Err(LinkFailure::Expired);
        }
        let me = (options.me)().ok_or(LinkFailure::Failed)?;
        if code.hub == me.device {
            return Err(LinkFailure::Itself);
        }
        let request = controller_request(&code, &me, now).map_err(|_| LinkFailure::Failed)?;
        let draft = LinkRecord {
            pairing: request.keys.pairing.clone(),
            relay_id: request.relay.clone(),
            hub: LinkedHub { device: code.hub.clone(), name: code.name.clone(), computer: String::new() },
            lan: code.lan.clone(),
            relay: code.relay.clone(),
            tx: sodium::base64url(&request.keys.tx),
            rx: sodium::base64url(&request.keys.rx),
            paired: now,
            next: 0,
            window: ReplayWindow::default(),
        };
        let mut session = LinkSession::new(draft, None).ok_or(LinkFailure::Failed)?;
        let wait = Wait { deadline: Instant::now() + options.timing.pair_wait, cancelled };
        // The hub's addresses in this network in turn; the first that opens takes the request and is kept until the
        // press there.
        for address in &code.lan {
            wait.check()?;
            let Some(mut socket) = open_lan_socket(address, options.timing.lan_wait) else { continue };
            socket.send(&request.text);
            digits(&request.digits);
            let answer = wait.answer(&mut socket, &mut session, &request);
            socket.close();
            // Closed before any answer: the hub refused the request, or went away.
            return self.linked(answer?.unwrap_or(PairAnswer::Rejected(String::new())), &code, &session, &me);
        }
        // Through the relay: the request into the hub's mailbox, then the link's socket until `pair.accept` waits there.
        let auth = (options.auth)().ok_or(LinkFailure::Unreachable)?;
        if auth.url != code.relay {
            return Err(LinkFailure::OtherRelay);
        }
        if self.outage.paused_until(Instant::now()).is_some_and(|until| until >= wait.deadline) {
            return Err(LinkFailure::Unreachable);
        }
        match options.api.post_rendezvous(&auth, &request.rendezvous, &request.sealed) {
            200..=299 => {}
            0 => return Err(LinkFailure::Unreachable),
            _ => return Err(LinkFailure::Failed),
        }
        digits(&request.digits);
        loop {
            wait.check()?;
            if let Some(until) = self.outage.paused_until(Instant::now()) {
                if until >= wait.deadline {
                    return Err(LinkFailure::Unreachable);
                }
                wait.sleep(options.timing.down_pause.recheck.min(until - Instant::now()))?;
                continue;
            }
            match options.api.socket(&auth, &request.relay) {
                Ok(mut socket) => {
                    let answer = wait.answer(&mut *socket, &mut session, &request);
                    socket.close();
                    match answer {
                        Ok(Some(answer)) => return self.linked(answer, &code, &session, &me),
                        Ok(None) => {}
                        // The relay's refusal for Pro outlives a code: an end now, not a silent wait.
                        Err(failure) => return Err(failure),
                    }
                }
                Err(refusal) if refusal.is_down() => self.outage.down(refusal, options.timing.down_pause, Instant::now()),
                // The pairing is registered there only after the press.
                Err(_) => {}
            }
            wait.sleep(options.timing.retry * 2)?;
        }
    }

    fn linked(self: &Arc<Self>, answer: PairAnswer, code: &PairingCode, session: &LinkSession, me: &ControllerInfo) -> Result<LinkRecord, LinkFailure> {
        let accept = match answer {
            PairAnswer::Accepted(accept) => accept,
            PairAnswer::Rejected(reason) => return Err(LinkFailure::Refused(reason)),
        };
        if accept.computer.eq_ignore_ascii_case(&me.computer) {
            return Err(LinkFailure::Itself);
        }
        let mut record = session.record().clone();
        record.relay = if is_relay_url(&accept.relay) { accept.relay } else { code.relay.clone() };
        record.hub = LinkedHub { device: accept.hub, name: accept.hub_name, computer: accept.computer };
        record.paired = (self.options.now)();
        if let Err(error) = self.options.store.save(&record) {
            eprintln!("Links: the link with {} could not be written: {error}", record.hub.name);
            return Err(LinkFailure::Failed);
        }
        let kept = LinkSession::new(record.clone(), Some(self.options.store.clone())).ok_or(LinkFailure::Failed)?;
        self.lock().sessions.insert(record.pairing.clone(), kept);
        eprintln!("Links: linked with {}", record.hub.name);
        (self.options.events)(LinkEvent::Linked(record.clone()));
        self.connect(&record.pairing);
        Ok(record)
    }

    // The connection

    fn connect(self: &Arc<Self>, pairing: &str) {
        {
            let mut state = self.lock();
            if state.stopped || state.kept.iter().any(|kept| kept == pairing) {
                return;
            }
            state.kept.push(pairing.to_owned());
        }
        let (inner, pairing) = (self.clone(), pairing.to_owned());
        std::thread::spawn(move || {
            inner.keep_connected(&pairing);
            inner.lock().kept.retain(|kept| *kept != pairing);
        });
    }

    fn keep_connected(self: &Arc<Self>, pairing: &str) {
        let timing = self.options.timing;
        let mut pause = timing.retry;
        while let Some(record) = self.record(pairing) {
            let started = Instant::now();
            let mut line = lan_line(&record.lan, timing.lan_wait).or_else(|| self.relay_line(&record));
            let opened = line.is_some();
            while let Some((socket, route)) = line.take() {
                // The relay's socket stays open whether the hub is there or not, and a hub whose app started again may
                // never come to the relay: this network is tried again meanwhile.
                let again = (route == Route::Relay && !record.lan.is_empty()).then(|| LanAgain::start(record.lan.clone(), timing));
                line = self.run(socket, route, pairing, &record, again.as_ref());
            }
            pause = if opened && started.elapsed() >= timing.retry * 10 { timing.retry } else { (pause * 2).min(timing.retry * 30) };
            let until = Instant::now() + pause;
            while Instant::now() < until && self.record(pairing).is_some() {
                std::thread::sleep(Duration::from_millis(100).min(until.saturating_duration_since(Instant::now())));
            }
        }
    }

    fn relay_line(&self, record: &LinkRecord) -> Option<Line> {
        let now = Instant::now();
        if self.lock().relay_paused.get(&record.pairing).is_some_and(|until| *until > now) || self.outage.paused_until(now).is_some() {
            return None;
        }
        let auth = (self.options.auth)().filter(|auth| auth.url == record.relay)?;
        match self.options.api.socket(&auth, &record.relay_id) {
            Ok(socket) => {
                self.outage.up();
                Some((socket, Route::Relay))
            }
            Err(refusal) => {
                if refusal.is_down() {
                    self.outage.down(refusal, self.options.timing.down_pause, now);
                }
                None
            }
        }
    }

    /// One socket until it closes; a socket in this network found meanwhile is returned to go on with.
    fn run(&self, mut socket: Box<dyn RelaySocket>, route: Route, pairing: &str, record: &LinkRecord, again: Option<&LanAgain>) -> Option<Line> {
        static NEXT: AtomicU64 = AtomicU64::new(1);
        let number = NEXT.fetch_add(1, Ordering::Relaxed);
        let (orders, taken) = channel();
        {
            let mut state = self.lock();
            if state.stopped || !state.sessions.contains_key(pairing) {
                socket.close();
                return None;
            }
            state.sockets.insert(pairing.to_owned(), (number, orders));
        }
        let (timing, name) = (self.options.timing, &record.hub.name);
        let mut greeted = route == Route::Lan;
        if greeted {
            eprintln!("Links: {name} connected in this network");
            self.update(pairing, |state| (state.online, state.route) = (true, Some(Route::Lan)));
            self.greet(pairing);
        }
        let mut next = None;
        'open: loop {
            loop {
                match taken.try_recv() {
                    Ok(Order::Send(text)) => {
                        if !socket.send(&text) {
                            break 'open;
                        }
                    }
                    Ok(Order::Close) | Err(TryRecvError::Disconnected) => break 'open,
                    Err(TryRecvError::Empty) => break,
                }
            }
            if let Some(found) = again.and_then(|again| again.found.try_recv().ok()) {
                next = Some(found);
                break;
            }
            match socket.read() {
                SocketRead::Nothing => {
                    if !socket.alive(timing.ping_every, timing.ping_wait) {
                        eprintln!("Links: {name} does not answer, opening the link again");
                        break;
                    }
                }
                SocketRead::Closed(code) => {
                    if route == Route::Relay && code == Some(PRO_REQUIRED) {
                        eprintln!("Links: the relay refused {name} (Pro)");
                        self.lock().relay_paused.insert(pairing.to_owned(), Instant::now() + timing.pro_pause);
                    }
                    break;
                }
                SocketRead::Text(text) => {
                    let first = !std::mem::replace(&mut greeted, true);
                    if first {
                        // The relay's presence notice comes first: the socket is open.
                        eprintln!("Links: {name} reached through the relay");
                        self.update(pairing, |state| state.route = Some(Route::Relay));
                        self.greet(pairing);
                    }
                    if let Some(notice) = relay_notice(text.as_bytes()) {
                        if let Some(notice) = notice.filter(|notice| notice.side == "hub") {
                            let was = self.lock().states.get(pairing).is_some_and(|state| state.online);
                            self.update(pairing, |state| state.online = notice.online);
                            // It came back: what was sent while it was away went nowhere.
                            if notice.online && !was && !first {
                                self.greet(pairing);
                            }
                        }
                        continue;
                    }
                    let opened = match self.lock().sessions.get_mut(pairing) {
                        Some(session) => session.open(text.as_bytes()),
                        // Unpaired just now: `unpair` still has to go out, and the order to close comes after it.
                        None => continue,
                    };
                    if let Ok(Envelope::Known(message)) = opened {
                        self.handle(message, pairing);
                    }
                }
            }
        }
        socket.close();
        {
            let mut state = self.lock();
            if state.sockets.get(pairing).is_some_and(|(open, _)| *open == number) {
                state.sockets.remove(pairing);
            }
            // Nobody answers these any more.
            state.waiting.retain(|_, (of, _)| of != pairing);
        }
        self.update(pairing, |state| (state.online, state.route) = (false, None));
        next
    }

    fn greet(&self, pairing: &str) {
        let Some(me) = (self.options.me)() else { return };
        let hello = Out::object(vec![
            ("device", Out::str(&me.device)),
            ("name", Out::str(cut_to_bytes(&me.name, 128))),
            ("role", Out::str("phone")),
            ("platform", Out::str(me.platform.as_str())),
            ("app", Out::str(cut_to_bytes(&me.app, 32))),
            ("protocols", Out::Array(vec![Out::Integer(1)])),
            ("computer", Out::str(&me.computer)),
        ]);
        let at = (self.options.now)();
        self.lock().send(pairing, &message(MessageType::Hello.as_str(), hello, None, None, at));
        self.sync(pairing);
    }

    /// Asks for the whole state.
    fn sync(&self, pairing: &str) {
        let bytes = message(MessageType::Sync.as_str(), Out::object(vec![("rev", Out::Null)]), None, None, (self.options.now)());
        self.lock().send(pairing, &bytes);
    }

    fn handle(&self, message: Message, pairing: &str) {
        let now = (self.options.now)();
        let number = |key: &str| message.b.get(key).and_then(safe_integer);
        match message.t {
            MessageType::State => {
                let (Some(rev), Some(c)) = (number("rev"), message.b.get("c").and_then(Value::as_object)) else { return };
                let collections = c
                    .iter()
                    .map(|(name, items)| (name.clone(), items.as_array().into_iter().flatten().filter_map(|item| Some((item_id(item)?, item.clone()))).collect()))
                    .collect();
                self.update(pairing, |state| {
                    *state = HubState { rev: Some(rev), collections, online: true, route: state.route, last_seen: Some(now) };
                });
            }
            MessageType::Patch => {
                let (Some(rev), Some(base), Some(ops)) = (number("rev"), number("base"), message.b.get("ops").and_then(Value::as_array)) else { return };
                let known = self.lock().states.get(pairing).and_then(|state| state.rev);
                if known != Some(base) {
                    // On a base this side doesn't have: the whole state again.
                    return self.sync(pairing);
                }
                self.update(pairing, |state| {
                    for op in ops {
                        let Some(collection) = op.get("c").and_then(Value::as_str) else { continue };
                        let items = state.collections.entry(collection.to_owned()).or_default();
                        match op.get("op").and_then(Value::as_str) {
                            Some("put") => {
                                if let Some((id, item)) = op.get("v").and_then(|item| Some((item_id(item)?, item.clone()))) {
                                    items.insert(id, item);
                                }
                            }
                            Some("del") => {
                                if let Some(id) = op.get("id").and_then(Value::as_str) {
                                    items.remove(id);
                                }
                            }
                            _ => {}
                        }
                    }
                    (state.rev, state.last_seen, state.online) = (Some(rev), Some(now), true);
                });
            }
            MessageType::Unpair => {
                eprintln!("Links: the other computer unlinked this one");
                self.forget(pairing);
                (self.options.events)(LinkEvent::Unpaired(pairing.to_owned()));
            }
            // Every answer the hub gives, under `reply` or its own type.
            _ => {
                let waiting = message.re.as_ref().and_then(|re| {
                    let mut state = self.lock();
                    state.waiting.get(re).is_some_and(|(of, _)| of == pairing).then(|| state.waiting.remove(re))?
                });
                if let Some((_, answer)) = waiting {
                    let _ = answer.send(message);
                }
            }
        }
    }
}

fn item_id(item: &Value) -> Option<String> {
    item.get("id")?.as_str().map(str::to_owned)
}

fn lan_line(addresses: &[String], wait: Duration) -> Option<Line> {
    addresses.iter().find_map(|address| open_lan_socket(address, wait)).map(|socket| (Box::new(socket) as Box<dyn RelaySocket>, Route::Lan))
}

/// While a link is on the relay: the hub's addresses in this network tried every `lan_retry`; the first that answers is
/// handed over open. Stops when dropped.
struct LanAgain {
    found: Receiver<Line>,
    stop: Arc<AtomicBool>,
}

impl LanAgain {
    fn start(addresses: Vec<String>, timing: Timing) -> LanAgain {
        let (send, found) = channel();
        let stop = Arc::new(AtomicBool::new(false));
        let stopped = stop.clone();
        std::thread::spawn(move || loop {
            let until = Instant::now() + timing.lan_retry;
            while Instant::now() < until {
                if stopped.load(Ordering::Relaxed) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(100).min(timing.lan_retry));
            }
            if let Some(line) = lan_line(&addresses, timing.lan_wait) {
                let _ = send.send(line);
                return;
            }
        });
        LanAgain { found, stop }
    }
}

impl Drop for LanAgain {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

/// How long a pairing may wait, and whether the person gave up.
struct Wait<'a> {
    deadline: Instant,
    cancelled: &'a AtomicBool,
}

impl Wait<'_> {
    fn check(&self) -> Result<(), LinkFailure> {
        if self.cancelled.load(Ordering::Relaxed) {
            return Err(LinkFailure::Cancelled);
        }
        if Instant::now() >= self.deadline { Err(LinkFailure::Timeout) } else { Ok(()) }
    }

    fn sleep(&self, time: Duration) -> Result<(), LinkFailure> {
        let until = Instant::now() + time;
        while Instant::now() < until {
            self.check()?;
            std::thread::sleep(Duration::from_millis(50).min(time));
        }
        self.check()
    }

    /// The hub's answer on one socket; None when the socket closed first.
    fn answer(&self, socket: &mut dyn RelaySocket, session: &mut LinkSession, request: &OutgoingRequest) -> Result<Option<PairAnswer>, LinkFailure> {
        loop {
            self.check()?;
            match socket.read() {
                SocketRead::Nothing => {}
                // The hub refuses a request outright with a close code of its own.
                SocketRead::Closed(Some(close::PAIRING_REFUSED)) => return Ok(Some(PairAnswer::Rejected(String::new()))),
                SocketRead::Closed(Some(PRO_REQUIRED)) => return Err(LinkFailure::Unreachable),
                SocketRead::Closed(_) => return Ok(None),
                SocketRead::Text(text) => {
                    if relay_notice(text.as_bytes()).is_some() {
                        continue;
                    }
                    let Ok(Envelope::Known(message)) = session.open(text.as_bytes()) else { continue };
                    match pair_answer(&message, &request.hash) {
                        Ok(Some(answer)) => return Ok(Some(answer)),
                        Ok(None) => {}
                        Err(refusal) => return Err(LinkFailure::Refused(refusal.code().to_owned())),
                    }
                }
            }
        }
    }
}
