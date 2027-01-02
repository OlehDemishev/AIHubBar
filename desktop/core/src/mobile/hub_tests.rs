//! The hub's side of pairing and connections, with a phone made of the same primitives the vectors check (the Mac's
//! `MobileHubTests`), then the same over a real socket on this computer.

use std::sync::atomic::{AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::Value;

use super::encoding::Out;
use super::frame::{seal_frame, FrameReceiver, ReplayWindow};
use super::hub::{BasicHandler, Connection, Hub, HubEvent, HubIdentity, HubInfo, PendingPairing};
use super::lan::LanServer;
use super::messages::{message, new_message_id, parse_message, Envelope, Message, MessageType};
use super::pairing::{parse_pairing_url, phone_session_keys, proof, rendezvous, request_hash, sas, KeyPair, PairingCode, Platform, SessionKeys};
use super::store::PairingStore;
use super::sodium;

#[derive(Default)]
struct FakeConnection {
    id: u64,
    sent: Mutex<Vec<String>>,
    closed: Mutex<Option<(u16, String)>>,
}

impl FakeConnection {
    fn new() -> Arc<FakeConnection> {
        static NEXT: AtomicI64 = AtomicI64::new(1);
        Arc::new(FakeConnection { id: NEXT.fetch_add(1, Ordering::Relaxed) as u64, ..Default::default() })
    }

    fn sent(&self) -> Vec<String> {
        self.sent.lock().unwrap().clone()
    }

    fn closed(&self) -> Option<(u16, String)> {
        self.closed.lock().unwrap().clone()
    }
}

impl Connection for FakeConnection {
    fn id(&self) -> u64 {
        self.id
    }

    fn send(&self, text: String) {
        self.sent.lock().unwrap().push(text);
    }

    fn close(&self, code: u16, reason: &str) {
        *self.closed.lock().unwrap() = Some((code, reason.to_owned()));
    }
}

fn dynamic(connection: &Arc<FakeConnection>) -> Arc<dyn Connection> {
    connection.clone()
}

/// The phone's side: a fresh key per pairing, its request, its frames.
struct Phone {
    keys: KeyPair,
    code: PairingCode,
    name: String,
    session: Option<SessionKeys>,
    next: i64,
    window: ReplayWindow,
}

impl Phone {
    fn new(url: &str, name: &str) -> Phone {
        Phone { keys: KeyPair::generate(), code: parse_pairing_url(url).unwrap(), name: name.into(), session: None, next: 0, window: ReplayWindow::default() }
    }

    /// `{"rv", "sealed"}` as the phone sends it, and the sealed bytes.
    fn request(&self, at: i64) -> (String, Vec<u8>) {
        let body = Out::object(vec![
            ("v", Out::Integer(1)),
            ("t", Out::str("pair.request")),
            ("phone_key", Out::str(sodium::base64url(&self.keys.public_key))),
            ("device", Out::str("fedcba9876543210")),
            ("name", Out::str(&self.name)),
            ("platform", Out::str("ios")),
            ("model", Out::str("iPhone18,2")),
            ("app", Out::str("1.0.0")),
            ("proof", Out::str(sodium::base64url(&proof(&self.code.secret, &self.keys.public_key)))),
            ("at", Out::Integer(at)),
        ]);
        let sealed = sodium::seal(&body.bytes(), &self.code.hub_key).unwrap();
        let text = Out::object(vec![("rv", Out::str(rendezvous(&self.code.secret))), ("sealed", Out::str(sodium::base64url(&sealed)))]).text();
        (text, sealed)
    }

    /// The same request from another computer: `macos`, its computer id, offering to be seen back.
    fn computer_request(&self, at: i64) -> String {
        let body = Out::object(vec![
            ("v", Out::Integer(1)),
            ("t", Out::str("pair.request")),
            ("phone_key", Out::str(sodium::base64url(&self.keys.public_key))),
            ("device", Out::str("1122334455667788")),
            ("name", Out::str(&self.name)),
            ("platform", Out::str("macos")),
            ("model", Out::str("Mac14,2")),
            ("app", Out::str("0.17.0")),
            ("proof", Out::str(sodium::base64url(&proof(&self.code.secret, &self.keys.public_key)))),
            ("at", Out::Integer(at)),
            ("computer", Out::str("C0FFEE00-0000-4000-8000-000000000002")),
            ("reverse", Out::Bool(true)),
        ]);
        let sealed = sodium::seal(&body.bytes(), &self.code.hub_key).unwrap();
        Out::object(vec![("rv", Out::str(rendezvous(&self.code.secret))), ("sealed", Out::str(sodium::base64url(&sealed)))]).text()
    }

    fn keys_ready(&mut self) -> SessionKeys {
        if self.session.is_none() {
            self.session = Some(phone_session_keys(&self.keys, &self.code.hub_key, &self.code.secret).unwrap());
        }
        self.session.clone().unwrap()
    }

    fn frame(&mut self, t: &str, body: Out, id: Option<&str>, at: i64) -> Vec<u8> {
        let keys = self.keys_ready();
        let frame = seal_frame(&keys, self.next, &message(t, body, id, None, at), None).unwrap();
        self.next += 1;
        frame.json().into_bytes()
    }

    /// Opens what the hub sent.
    fn open(&mut self, text: &str) -> Message {
        let keys = self.keys_ready();
        let mut receiver = FrameReceiver::new(keys, self.window.clone(), |_: &ReplayWindow| Ok(()));
        let bytes = receiver.receive(text.as_bytes()).unwrap();
        self.window = receiver.window().clone();
        match parse_message(&bytes).unwrap() {
            Envelope::Known(message) => message,
            Envelope::Unknown { t, .. } => panic!("unknown {t}"),
        }
    }
}

struct Fixture {
    folder: std::path::PathBuf,
    identity: HubIdentity,
    info: HubInfo,
    events: Arc<Mutex<Vec<HubEvent>>>,
    clock: Arc<AtomicI64>,
}

impl Fixture {
    fn new() -> Fixture {
        Fixture {
            folder: std::env::temp_dir().join(format!("claudepult-mobile-hub-{}", sodium::base64url(&sodium::random(6)))),
            identity: HubIdentity { device: "0123456789abcdef".into(), computer: "C0FFEE00-0000-4000-8000-000000000001".into(), keys: KeyPair::generate() },
            info: HubInfo { name: "RedmiBook".into(), relay: "https://relay.example".into(), app: "0.1.17".into(), platform: "windows".into() },
            events: Arc::default(),
            clock: Arc::new(AtomicI64::new(1_764_420_000)),
        }
    }

    fn store(&self) -> PairingStore {
        PairingStore::new(self.folder.clone(), "PC-A".into())
    }

    fn hub(&self) -> Hub {
        let (events, clock) = (self.events.clone(), self.clock.clone());
        Hub::new(
            self.identity.clone(),
            self.store(),
            Box::new(BasicHandler { computer: self.identity.computer.clone(), name: self.info.name.clone() }),
            self.info.clone(),
            Box::new(move || clock.load(Ordering::Relaxed)),
            Box::new(move |event| events.lock().unwrap().push(event)),
        )
    }

    fn now(&self) -> i64 {
        self.clock.load(Ordering::Relaxed)
    }

    fn advance(&self, seconds: i64) {
        self.clock.fetch_add(seconds, Ordering::Relaxed);
    }

    fn events(&self) -> Vec<HubEvent> {
        self.events.lock().unwrap().clone()
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.folder);
    }
}

/// Pairs a phone with the hub over a fake connection.
fn pair(hub: &mut Hub, fixture: &Fixture) -> (Phone, Arc<FakeConnection>) {
    let mut phone = Phone::new(&hub.new_code(&["192.168.1.20:47321".into()]).unwrap(), "iPhone Олега");
    let socket = FakeConnection::new();
    hub.received(phone.request(fixture.now()).0.as_bytes(), &dynamic(&socket));
    hub.decide(true);
    let accept = phone.open(socket.sent().last().unwrap());
    assert_eq!(accept.t, MessageType::PairAccept);
    (phone, socket)
}

fn sync_body() -> Out {
    Out::object(vec![("rev", Out::Null)])
}

fn error_code(message: &Message) -> Option<&str> {
    message.b.get("error").and_then(|e| e.get("code")).and_then(Value::as_str)
}

// Pairing

#[test]
fn pairs_after_the_press_only() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let url = hub.new_code(&["192.168.1.20:47321".into()]).unwrap();
    assert!(hub.is_needed());
    let mut phone = Phone::new(&url, "iPhone Олега");
    let socket = FakeConnection::new();
    let (text, sealed) = phone.request(fixture.now());
    hub.received(text.as_bytes(), &dynamic(&socket));
    assert!(socket.sent().is_empty() && socket.closed().is_none());
    let digits = sas(&phone.code.hub_key, &phone.keys.public_key, &phone.code.secret);
    assert_eq!(
        fixture.events().last(),
        Some(&HubEvent::Pending(Some(PendingPairing { name: "iPhone Олега".into(), platform: Platform::Ios, model: "iPhone18,2".into(), digits })))
    );
    assert!(hub.pairings().is_empty());

    hub.decide(true);
    let accept = phone.open(&socket.sent()[0]);
    assert_eq!(accept.t, MessageType::PairAccept);
    assert_eq!(accept.b["request"], Value::String(request_hash(&sealed)));
    assert_eq!(accept.b["hub"], "0123456789abcdef");
    assert_eq!(accept.b["computer"], Value::String(fixture.identity.computer.clone()));
    let pairings = hub.pairings();
    assert_eq!(pairings.len(), 1);
    assert_eq!((pairings[0].phone.name.as_str(), pairings[0].next), ("iPhone Олега", 1));
    // The pairing is on disk; the code is used up.
    assert_eq!(fixture.store().load_all().records, pairings);
    hub.received(Phone::new(&url, "Other").request(fixture.now()).0.as_bytes(), &dynamic(&FakeConnection::new()));
    assert_eq!(hub.pairings().len(), 1);
}

#[test]
fn a_declined_request_is_rejected() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let mut phone = Phone::new(&hub.new_code(&[]).unwrap(), "iPhone Олега");
    let socket = FakeConnection::new();
    hub.received(phone.request(fixture.now()).0.as_bytes(), &dynamic(&socket));
    hub.decide(false);
    let reject = phone.open(&socket.sent()[0]);
    assert_eq!((reject.t, reject.b["reason"].as_str()), (MessageType::PairReject, Some("declined")));
    assert!(hub.pairings().is_empty() && fixture.store().load_all().records.is_empty());
    // «Отклонить» ended the code: the same request again doesn't bring the question back.
    let before = fixture.events().len();
    let again = FakeConnection::new();
    hub.received(phone.request(fixture.now()).0.as_bytes(), &dynamic(&again));
    assert_eq!(again.closed().map(|(code, _)| code), Some(super::hub::close::PAIRING_REFUSED));
    assert_eq!(fixture.events().len(), before);
    assert!(!hub.is_needed());
}

/// Past 240 messages a minute a pairing is not answered at all, then again after the minute.
#[test]
fn a_phone_cannot_ask_without_end() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, socket) = pair(&mut hub, &fixture);
    let sent = socket.sent().len();
    for _ in 0..super::hub::MESSAGES_PER_MINUTE {
        hub.received(&phone.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    }
    assert_eq!(socket.sent().len(), sent + super::hub::MESSAGES_PER_MINUTE);
    hub.received(&phone.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    assert_eq!(socket.sent().len(), sent + super::hub::MESSAGES_PER_MINUTE, "nothing, not even a refusal");
    fixture.advance(61);
    hub.received(&phone.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    assert_eq!(socket.sent().len(), sent + super::hub::MESSAGES_PER_MINUTE + 1);
}

#[test]
fn a_second_request_for_one_code_cancels_both() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let url = hub.new_code(&[]).unwrap();
    let (mut first, mut second) = (Phone::new(&url, "iPhone Олега"), Phone::new(&url, "Чужой"));
    let (one, two) = (FakeConnection::new(), FakeConnection::new());
    hub.received(first.request(fixture.now()).0.as_bytes(), &dynamic(&one));
    hub.received(second.request(fixture.now()).0.as_bytes(), &dynamic(&two));
    assert_eq!(first.open(&one.sent()[0]).b["reason"], "conflict");
    assert_eq!(second.open(&two.sent()[0]).b["reason"], "conflict");
    assert_eq!(two.closed(), Some((4003, "conflict".into())));
    assert!(fixture.events().contains(&HubEvent::Conflict));
    hub.decide(true);
    assert!(hub.pairings().is_empty());
    // The same first request again: still dead.
    let three = FakeConnection::new();
    hub.received(first.request(fixture.now()).0.as_bytes(), &dynamic(&three));
    assert_eq!(three.closed().map(|c| c.0), Some(4003));
}

#[test]
fn refused_requests_close_with_their_code() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let no_code = FakeConnection::new();
    hub.received(br#"{"rv":"00","sealed":"AAAA"}"#, &dynamic(&no_code));
    assert_eq!(no_code.closed().map(|c| c.0), Some(4003));

    let phone = Phone::new(&hub.new_code(&[]).unwrap(), "iPhone Олега");
    fixture.advance(301);
    let late = FakeConnection::new();
    hub.received(phone.request(fixture.now()).0.as_bytes(), &dynamic(&late));
    assert_eq!(late.closed(), Some((4003, "expired".into())));

    let garbage = FakeConnection::new();
    hub.received(b"not json", &dynamic(&garbage));
    assert_eq!(garbage.closed().map(|c| c.0), Some(4002));
}

#[test]
fn a_new_code_drops_the_waiting_request() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let mut phone = Phone::new(&hub.new_code(&[]).unwrap(), "iPhone Олега");
    let socket = FakeConnection::new();
    hub.received(phone.request(fixture.now()).0.as_bytes(), &dynamic(&socket));
    hub.new_code(&[]).unwrap();
    assert_eq!(phone.open(&socket.sent()[0]).b["reason"], "expired");
    assert_eq!(fixture.events().last(), Some(&HubEvent::Pending(None)));
}

#[test]
fn the_request_goes_when_its_socket_closes() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let phone = Phone::new(&hub.new_code(&[]).unwrap(), "iPhone Олега");
    let socket = FakeConnection::new();
    hub.received(phone.request(fixture.now()).0.as_bytes(), &dynamic(&socket));
    hub.closed(&*socket);
    assert_eq!(fixture.events().last(), Some(&HubEvent::Pending(None)));
    hub.decide(true);
    assert!(hub.pairings().is_empty());
}

// A connection

#[test]
fn hello_and_sync() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, _) = pair(&mut hub, &fixture);
    let socket = FakeConnection::new();
    let hello = Out::object(vec![
        ("device", Out::str("fedcba9876543210")),
        ("name", Out::str("iPhone Олега")),
        ("role", Out::str("phone")),
        ("platform", Out::str("ios")),
        ("app", Out::str("1.0.0")),
        ("protocols", Out::Array(vec![Out::Integer(1)])),
    ]);
    hub.received(&phone.frame("hello", hello, None, fixture.now()), &dynamic(&socket));
    hub.received(&phone.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    assert_eq!(socket.sent().len(), 2);
    let hello = phone.open(&socket.sent()[0]);
    assert_eq!((hello.t, hello.b["role"].as_str(), hello.b["platform"].as_str()), (MessageType::Hello, Some("hub"), Some("windows")));
    assert_eq!(hello.b["computer"], Value::String(fixture.identity.computer.clone()));
    let state = phone.open(&socket.sent()[1]);
    assert_eq!(state.t, MessageType::State);
    assert_eq!(state.b["c"]["computers"].as_array().map(Vec::len), Some(1));
}

#[test]
fn refused_frames_are_dropped_and_unknown_types_answered() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, _) = pair(&mut hub, &fixture);
    let socket = FakeConnection::new();
    let sync = phone.frame("sync", sync_body(), None, fixture.now());
    hub.received(&sync, &dynamic(&socket));
    hub.received(&sync, &dynamic(&socket)); // a replay: dropped, no answer
    assert_eq!(socket.sent().len(), 1);
    let id = new_message_id();
    hub.received(&phone.frame("future.thing", Out::object(vec![]), Some(&id), fixture.now()), &dynamic(&socket));
    let reply = phone.open(socket.sent().last().unwrap());
    assert_eq!((reply.t, reply.re.as_deref(), error_code(&reply)), (MessageType::Reply, Some(id.as_str()), Some("unknown")));
}

#[test]
fn commands_are_checked_before_the_handler() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, socket) = pair(&mut hub, &fixture);
    let answer = || Out::object(vec![("id", Out::str("req-1")), ("allow", Out::Bool(true))]);
    let code_of = |phone: &mut Phone, index: usize| error_code(&phone.open(&socket.sent()[index])).map(str::to_owned);
    hub.received(&phone.frame("approval.answer", answer(), None, fixture.now() - 301), &dynamic(&socket));
    assert_eq!(code_of(&mut phone, 1).as_deref(), Some("expired"));
    hub.received(&phone.frame("approval.answer", Out::object(vec![("id", Out::str("req-1"))]), None, fixture.now()), &dynamic(&socket));
    assert_eq!(code_of(&mut phone, 2).as_deref(), Some("invalid"));
    for _ in 0..30 {
        hub.received(&phone.frame("approval.answer", answer(), None, fixture.now()), &dynamic(&socket));
    }
    assert_eq!(code_of(&mut phone, 32).as_deref(), Some("not_allowed")); // BasicHandler: nothing here yet
    hub.received(&phone.frame("approval.answer", answer(), None, fixture.now()), &dynamic(&socket));
    assert_eq!(code_of(&mut phone, 33).as_deref(), Some("rate_limited"));
    fixture.advance(61);
    hub.received(&phone.frame("approval.answer", answer(), None, fixture.now()), &dynamic(&socket));
    assert_eq!(code_of(&mut phone, 34).as_deref(), Some("not_allowed"));
}

#[test]
fn a_socket_belongs_to_one_pairing() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut first, _) = pair(&mut hub, &fixture);
    let (mut second, _) = pair(&mut hub, &fixture);
    let socket = FakeConnection::new();
    hub.received(&first.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    hub.received(&second.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    assert_eq!(socket.closed().map(|c| c.0), Some(4001));
    let stranger = FakeConnection::new();
    hub.received(br#"{"p":"00000000000000000000000000000000","d":1,"q":0,"n":"","c":""}"#, &dynamic(&stranger));
    assert_eq!(stranger.closed().map(|c| c.0), Some(4004));
}

#[test]
fn counters_and_window_survive_a_restart() {
    let fixture = Fixture::new();
    let (mut phone, socket) = pair(&mut fixture.hub(), &fixture);
    let mut hub = fixture.hub(); // the app restarted: the pairing is read back
    assert_eq!(hub.pairings().len(), 1);
    let sync = phone.frame("sync", sync_body(), None, fixture.now());
    hub.received(&sync, &dynamic(&socket));
    assert_eq!(phone.open(socket.sent().last().unwrap()).t, MessageType::State); // q 1, after pair.accept's 0
    let mut restarted = fixture.hub();
    let again = FakeConnection::new();
    restarted.received(&sync, &dynamic(&again)); // the window was on disk: still a replay
    assert!(again.sent().is_empty());
    assert_eq!(restarted.pairings()[0].next, 2);
}

#[test]
fn unpair_from_either_side() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, socket) = pair(&mut hub, &fixture);
    let id = hub.pairings()[0].pairing.clone();
    hub.unpair(&id);
    assert_eq!(phone.open(socket.sent().last().unwrap()).t, MessageType::Unpair);
    assert_eq!(socket.closed().map(|c| c.0), Some(4000));
    assert!(hub.pairings().is_empty() && fixture.store().load_all().records.is_empty());
    assert!(!hub.is_needed());

    let (mut other, other_socket) = pair(&mut hub, &fixture);
    hub.received(&other.frame("unpair", Out::object(vec![]), None, fixture.now()), &dynamic(&other_socket));
    assert_eq!(other_socket.closed().map(|c| c.0), Some(4000));
    assert!(hub.pairings().is_empty());
}

#[test]
fn a_pairing_from_another_computer_is_dropped() {
    let fixture = Fixture::new();
    pair(&mut fixture.hub(), &fixture);
    let events: Arc<Mutex<Vec<HubEvent>>> = Arc::default();
    let seen = events.clone();
    let elsewhere = Hub::new(
        fixture.identity.clone(),
        PairingStore::new(fixture.folder.clone(), "PC-B".into()),
        Box::new(BasicHandler { computer: "x".into(), name: "x".into() }),
        fixture.info.clone(),
        Hub::system_clock(),
        Box::new(move |event| seen.lock().unwrap().push(event)),
    );
    assert!(elsewhere.pairings().is_empty());
    assert!(matches!(events.lock().unwrap().first(), Some(HubEvent::Lost(ids)) if ids.len() == 1));
    assert!(fixture.store().load_all().records.is_empty());
}

// Over a real socket

fn wait_for(condition: impl Fn() -> bool) {
    for _ in 0..200 {
        if condition() {
            return;
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    assert!(condition(), "timed out");
}

fn read_text(socket: &mut tungstenite::WebSocket<tungstenite::stream::MaybeTlsStream<std::net::TcpStream>>) -> String {
    loop {
        match socket.read().unwrap() {
            tungstenite::Message::Text(text) => return text.as_str().to_owned(),
            tungstenite::Message::Close(frame) => panic!("closed: {frame:?}"),
            _ => {}
        }
    }
}

#[test]
fn pair_and_sync_over_the_lan_socket() {
    let fixture = Fixture::new();
    let hub = Arc::new(Mutex::new(fixture.hub()));
    let server = LanServer::start(hub.clone(), 0, true, None).unwrap();
    let port = server.port();
    let url = format!("ws://127.0.0.1:{port}/v1");
    let mut phone = Phone::new(&hub.lock().unwrap().new_code(&[format!("127.0.0.1:{port}")]).unwrap(), "iPhone Олега");

    let (mut pairing, _) = tungstenite::connect(&url).unwrap();
    pairing.send(tungstenite::Message::text(phone.request(fixture.now()).0)).unwrap();
    wait_for(|| fixture.events().iter().any(|e| matches!(e, HubEvent::Pending(Some(_)))));
    hub.lock().unwrap().decide(true);
    assert_eq!(phone.open(&read_text(&mut pairing)).t, MessageType::PairAccept);
    let _ = pairing.close(None);

    let (mut link, _) = tungstenite::connect(&url).unwrap();
    let sync = phone.frame("sync", sync_body(), None, fixture.now());
    link.send(tungstenite::Message::text(String::from_utf8(sync).unwrap())).unwrap();
    assert_eq!(phone.open(&read_text(&mut link)).t, MessageType::State);

    link.send(tungstenite::Message::binary(vec![1u8, 2, 3])).unwrap();
    let code = loop {
        match link.read() {
            Ok(tungstenite::Message::Close(Some(frame))) => break u16::from(frame.code),
            Ok(_) => {}
            Err(error) => panic!("no close frame: {error}"),
        }
    };
    assert_eq!(code, 4002);
    server.stop();
}

/// The server is announced in the network as `_aihubbar._tcp` and the system's own look finds it (Windows).
#[cfg(windows)]
#[test]
fn the_server_is_announced_in_the_network() {
    let fixture = Fixture::new();
    let hub = Arc::new(Mutex::new(fixture.hub()));
    let server = LanServer::start(hub, 0, true, Some(("ClaudePult test", "0123456789abcdef"))).unwrap();
    wait_for(|| server.announced());
    server.stop();
}

#[test]
fn lan_addresses_fit_the_qr_code() {
    let addresses = super::lan::lan_addresses(47321);
    eprintln!("LAN addresses: {addresses:?}");
    assert!(addresses.len() <= 4);
    assert!(addresses.iter().all(|a| super::pairing::is_lan_address(a) && a.ends_with(":47321")), "{addresses:?}");
}

/// A handler whose state changes between calls, as the app's does.
struct Counting(std::sync::Mutex<(super::state::Sent, i64)>);

impl super::hub::HubHandler for Counting {
    fn state(&self, _pairing: &super::store::PairingRecord) -> Out {
        let mut inner = self.0.lock().unwrap();
        let n = inner.1;
        inner.0.state(vec![("sessions", vec![("s".into(), Out::object(vec![("id", Out::str("s")), ("n", Out::Integer(n))]))])])
    }

    fn answer(&self, _c: &super::messages::HubCommand, _m: &Message, _p: &super::store::PairingRecord) -> Option<(MessageType, Out)> {
        None
    }

    fn patch(&self) -> Option<Out> {
        let mut inner = self.0.lock().unwrap();
        if !inner.0.has_state() {
            return None;
        }
        inner.1 += 1;
        let n = inner.1;
        inner.0.patch(vec![("sessions", vec![("s".into(), Out::object(vec![("id", Out::str("s")), ("n", Out::Integer(n))]))])])
    }
}

#[test]
fn patches_go_to_every_connected_phone_after_a_state() {
    let fixture = Fixture::new();
    let (events, clock) = (fixture.events.clone(), fixture.clock.clone());
    let mut hub = Hub::new(
        fixture.identity.clone(),
        fixture.store(),
        Box::new(Counting(Default::default())),
        fixture.info.clone(),
        Box::new(move || clock.load(Ordering::Relaxed)),
        Box::new(move |event| events.lock().unwrap().push(event)),
    );
    let (mut phone, socket) = pair(&mut hub, &fixture);
    assert!(hub.has_connections());
    assert!(hub.handler().patch().is_none(), "no patch before a state");
    hub.received(&phone.frame("sync", sync_body(), None, fixture.now()), &dynamic(&socket));
    let state = phone.open(socket.sent().last().unwrap());
    assert_eq!((state.t, state.b["rev"].as_i64()), (MessageType::State, Some(1)));
    let body = hub.handler().patch().unwrap();
    hub.broadcast(MessageType::Patch, body);
    let patch = phone.open(socket.sent().last().unwrap());
    assert_eq!(patch.t, MessageType::Patch);
    assert_eq!((patch.b["rev"].as_i64(), patch.b["base"].as_i64()), (Some(2), Some(1)));
    assert_eq!(patch.b["ops"][0]["v"]["n"].as_i64(), Some(1));
}

// push.prefs

fn prefs(events: Vec<(&str, Out)>, quiet: Out) -> Out {
    Out::object(vec![("events", Out::object(events)), ("quiet", quiet)])
}

#[test]
fn push_prefs_are_kept_and_answered_ok() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, socket) = pair(&mut hub, &fixture);
    let body = prefs(vec![("run", Out::Bool(false)), ("approval", Out::Bool(true))], Out::object(vec![("from", Out::Integer(23)), ("to", Out::Integer(7))]));
    hub.received(&phone.frame("push.prefs", body, None, fixture.now()), &dynamic(&socket));
    let reply = phone.open(socket.sent().last().unwrap());
    assert_eq!((reply.t, reply.b["ok"].as_bool()), (MessageType::Reply, Some(true)));
    let kept = fixture.store().load_all().records.remove(0).push.expect("kept with the pairing");
    assert_eq!(kept.events.get("run"), Some(&false));
    assert_eq!(kept.quiet, Some(super::messages::Quiet { from: 23, to: 7 }));
    // Read back after a restart.
    assert_eq!(fixture.hub().pairings()[0].push.as_ref(), Some(&kept));
}

#[test]
fn bad_push_prefs_are_invalid() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, socket) = pair(&mut hub, &fixture);
    hub.received(&phone.frame("push.prefs", prefs(vec![("everything", Out::Bool(false))], Out::Null), None, fixture.now()), &dynamic(&socket));
    assert_eq!(error_code(&phone.open(socket.sent().last().unwrap())), Some("invalid"));
    hub.received(&phone.frame("push.prefs", prefs(vec![], Out::object(vec![("from", Out::Integer(24)), ("to", Out::Integer(7))])), None, fixture.now()), &dynamic(&socket));
    assert_eq!(error_code(&phone.open(socket.sent().last().unwrap())), Some("invalid"));
    assert!(fixture.store().load_all().records[0].push.is_none());
}

#[test]
fn push_kinds_and_quiet_hours() {
    use super::store::PushPrefs;
    let none = PushPrefs { events: Default::default(), quiet: None };
    assert!(["approval", "waiting", "run", "limit", "stuck"].iter().all(|kind| none.allows(kind, 3)), "a phone without prefs gets everything");
    let off = PushPrefs { events: [("run".to_owned(), false)].into_iter().collect(), quiet: None };
    assert!(!off.allows("run", 12) && off.allows("waiting", 12));
    let night = PushPrefs { events: Default::default(), quiet: Some(super::messages::Quiet { from: 23, to: 7 }) };
    assert!(!night.allows("run", 23) && !night.allows("run", 0) && !night.allows("run", 6));
    assert!(night.allows("run", 7) && night.allows("run", 22), "half-open: 7 is out, 23 is in");
    assert!(night.allows("approval", 2), "a request still comes in quiet hours");
    let day = PushPrefs { events: Default::default(), quiet: Some(super::messages::Quiet { from: 9, to: 18 }) };
    assert!(!day.allows("limit", 9) && !day.allows("limit", 17) && day.allows("limit", 18) && day.allows("limit", 8));
}

/// One host gets four sockets; the fifth is closed straight away.
#[test]
fn the_listener_keeps_four_sockets_a_host() {
    let fixture = Fixture::new();
    let hub = Arc::new(Mutex::new(fixture.hub()));
    let server = LanServer::start(hub, 0, true, None).unwrap();
    let address = format!("ws://127.0.0.1:{}", server.port());
    let mut kept = Vec::new();
    for _ in 0..super::lan::MAX_CONNECTIONS_PER_HOST {
        kept.push(tungstenite::connect(&address).expect("within the limit").0);
    }
    assert!(tungstenite::connect(&address).is_err(), "one too many");
    drop(kept);
    wait_for(|| tungstenite::connect(&address).is_ok());
    server.stop();
}

#[path = "link_tests.rs"]
mod link_tests;
#[path = "relay_tests.rs"]
mod relay_tests;

// Computers as controllers (protocol README «Computers as controllers»)

#[test]
fn a_computer_pairs_after_the_press_and_is_not_seen_back() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let url = hub.new_code(&["192.168.1.20:47321".into()]).unwrap();
    let mut computer = Phone::new(&url, "MacBook Air");
    let socket = FakeConnection::new();
    hub.received(computer.computer_request(fixture.now()).as_bytes(), &dynamic(&socket));
    assert!(matches!(fixture.events().last(), Some(HubEvent::Pending(Some(pending))) if pending.platform == Platform::Macos));
    assert!(hub.pairings().is_empty());
    hub.decide(true);
    let accept = computer.open(&socket.sent()[0]);
    assert_eq!(accept.t, MessageType::PairAccept);
    // It offered to be seen back (`reverse`); this hub doesn't say yes to that.
    assert_eq!(accept.b.get("reverse"), None);
    assert_eq!(hub.pairings()[0].phone.platform, "macos");
}

#[test]
fn link_offer_and_session_continue_are_not_taken_here() {
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let (mut phone, socket) = pair(&mut hub, &fixture);
    let offer = Out::object(vec![("code", Out::str("aihubbar://pair?v=1&h=1122334455667788"))]);
    hub.received(&phone.frame("link.offer", offer, None, fixture.now()), &dynamic(&socket));
    assert_eq!(error_code(&phone.open(&socket.sent()[1])), Some("not_allowed"));
    let more = Out::object(vec![("session", Out::str("6f1d0c4e-9d1b-4f43-8a52-1e4b2c3d4e5f")), ("text", Out::str("Дальше"))]);
    hub.received(&phone.frame("session.continue", more, None, fixture.now()), &dynamic(&socket));
    assert_eq!(error_code(&phone.open(&socket.sent()[2])), Some("not_allowed"));
}
