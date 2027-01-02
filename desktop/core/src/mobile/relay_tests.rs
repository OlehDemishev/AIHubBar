//! The hub with a stand-in relay (the Mac's `MobileRelayTests`): the device, pairings registered before `pair.accept`,
//! the mailbox, pushes to phones that are away, unpairing there — then the real client against a small server on this
//! computer, over plain HTTP and a real WebSocket.

use std::collections::{HashMap, HashSet, VecDeque};
use std::io::{Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use super::super::hub::{decide, Hub, HubEvent};
use super::super::messages::MessageType;
use super::super::push::{push_additional_data, PushBody, PushKind, SealedPush};
use super::super::relay::*;
use super::super::sodium;
use super::{dynamic, sync_body, wait_for, FakeConnection, Fixture, Phone};

/// One socket of the stand-in relay, as the test holds it.
#[derive(Default)]
struct SocketEnd {
    to_hub: Mutex<VecDeque<String>>,
    from_hub: Mutex<Vec<String>>,
    closed: AtomicBool,
    close_code: Mutex<Option<u16>>,
}

impl SocketEnd {
    fn send_to_hub(&self, text: impl Into<String>) {
        self.to_hub.lock().unwrap().push_back(text.into());
    }

    fn from_hub(&self) -> Vec<String> {
        self.from_hub.lock().unwrap().clone()
    }
}

struct FakeSocket(Arc<SocketEnd>);

impl RelaySocket for FakeSocket {
    fn read(&mut self) -> SocketRead {
        if self.0.closed.load(Ordering::Relaxed) {
            return SocketRead::Closed(*self.0.close_code.lock().unwrap());
        }
        match self.0.to_hub.lock().unwrap().pop_front() {
            Some(text) => SocketRead::Text(text),
            None => {
                std::thread::sleep(Duration::from_millis(2));
                SocketRead::Nothing
            }
        }
    }

    fn send(&mut self, text: &str) -> bool {
        self.0.from_hub.lock().unwrap().push(text.to_owned());
        true
    }

    fn close(&mut self) {
        self.0.closed.store(true, Ordering::Relaxed);
    }
}

type Hook = Box<dyn Fn() + Send + Sync>;

/// The relay in memory.
#[derive(Default)]
struct FakeRelay {
    log: Mutex<Vec<String>>,
    down: AtomicBool,
    /// device → token.
    devices: Mutex<HashMap<String, String>>,
    taken_devices: Mutex<HashSet<String>>,
    /// relay id → device.
    pairings: Mutex<HashMap<String, String>>,
    /// An answer for every pairing registration instead of the real one.
    pairing_status: Mutex<Option<u16>>,
    before_pairing: Mutex<Option<Hook>>,
    mailbox: Mutex<Vec<String>>,
    remove_status: Mutex<Option<u16>>,
    pushes: Mutex<Vec<(String, PushKind, String, SealedPush)>>,
    sockets: Mutex<HashMap<String, Arc<SocketEnd>>>,
    /// What every socket's upgrade is answered with instead.
    socket_status: Mutex<Option<SocketRefusal>>,
    /// A close code every new socket gets at once.
    close_new: Mutex<Option<u16>>,
}

impl FakeRelay {
    fn known(&self, auth: &RelayAuth) -> bool {
        self.devices.lock().unwrap().get(&auth.device) == Some(&auth.token)
    }

    fn note(&self, text: String) {
        self.log.lock().unwrap().push(text);
    }

    fn log(&self) -> Vec<String> {
        self.log.lock().unwrap().clone()
    }

    fn count(&self, start: &str) -> usize {
        self.log().iter().filter(|line| line.starts_with(start)).count()
    }

    fn end(&self, relay: &str) -> Option<Arc<SocketEnd>> {
        self.sockets.lock().unwrap().get(relay).cloned()
    }

    fn is_down(&self) -> bool {
        self.down.load(Ordering::Relaxed)
    }
}

impl RelayApi for FakeRelay {
    fn register_device(&self, _url: &str, device: &str) -> DeviceResult {
        if self.is_down() {
            return DeviceResult::Unreachable;
        }
        self.note(format!("device {device}"));
        if self.taken_devices.lock().unwrap().contains(device) {
            return DeviceResult::Taken;
        }
        let token = format!("token-{}", self.count("device"));
        self.devices.lock().unwrap().insert(device.to_owned(), token.clone());
        DeviceResult::Token(token)
    }

    fn check_device(&self, auth: &RelayAuth) -> DeviceCheck {
        match (self.is_down(), self.known(auth)) {
            (true, _) => DeviceCheck::Unreachable,
            (_, true) => DeviceCheck::Known,
            (_, false) => DeviceCheck::Unknown,
        }
    }

    fn read_rendezvous(&self, auth: &RelayAuth, _rendezvous: &str) -> (u16, Vec<String>) {
        match (self.is_down(), self.known(auth)) {
            (true, _) => (0, Vec::new()),
            (_, false) => (401, Vec::new()),
            (_, true) => (200, self.mailbox.lock().unwrap().clone()),
        }
    }

    fn register_pairing(&self, auth: &RelayAuth, target: &RelayTarget) -> (u16, RelayRegistration) {
        if self.is_down() {
            return (0, RelayRegistration::Unreachable);
        }
        if !self.known(auth) {
            self.note("pairing 401".into());
            return (401, RelayRegistration::Unreachable);
        }
        if let Some(hook) = &*self.before_pairing.lock().unwrap() {
            hook();
        }
        self.note(format!("pairing {}", target.relay));
        match *self.pairing_status.lock().unwrap() {
            Some(409) => (409, RelayRegistration::Taken),
            Some(429) => (429, RelayRegistration::Full),
            Some(status) => (status, RelayRegistration::Unreachable),
            None => {
                self.pairings.lock().unwrap().insert(target.relay.clone(), auth.device.clone());
                (201, RelayRegistration::Registered)
            }
        }
    }

    fn remove_pairing(&self, auth: &RelayAuth, relay: &str) -> u16 {
        if self.is_down() {
            return 0;
        }
        self.note(format!("remove {relay}"));
        if !self.known(auth) {
            return 401;
        }
        if let Some(status) = *self.remove_status.lock().unwrap() {
            return status;
        }
        if self.pairings.lock().unwrap().remove(relay).is_some() { 204 } else { 404 }
    }

    fn send_push(&self, auth: &RelayAuth, relay: &str, kind: PushKind, collapse: &str, sealed: &SealedPush) -> (u16, PushOutcome) {
        if self.is_down() || !self.known(auth) {
            return (0, PushOutcome::Unreachable);
        }
        self.pushes.lock().unwrap().push((relay.to_owned(), kind, collapse.to_owned(), sealed.clone()));
        (202, PushOutcome::Sent)
    }

    fn socket(&self, auth: &RelayAuth, relay: &str) -> Result<Box<dyn RelaySocket>, SocketRefusal> {
        self.note(format!("socket {relay}"));
        if let Some(refusal) = *self.socket_status.lock().unwrap() {
            return Err(refusal);
        }
        if self.is_down() || !self.known(auth) || self.pairings.lock().unwrap().get(relay) != Some(&auth.device) {
            return Err(SocketRefusal::default());
        }
        let end = Arc::new(SocketEnd::default());
        if let Some(code) = *self.close_new.lock().unwrap() {
            *end.close_code.lock().unwrap() = Some(code);
            end.closed.store(true, Ordering::Relaxed);
        }
        end.send_to_hub(r#"{"relay":"presence","side":"phone","online":false}"#);
        self.sockets.lock().unwrap().insert(relay.to_owned(), end.clone());
        Ok(Box::new(FakeSocket(end)))
    }
}

struct Rig {
    fixture: Fixture,
    fake: Arc<FakeRelay>,
    relay: Relay,
    hub: Arc<Mutex<Hub>>,
    problems: Arc<Mutex<Vec<RelayProblem>>>,
    devices: Arc<Mutex<Vec<String>>>,
}

impl Rig {
    fn new() -> Rig {
        Rig::with(Arc::new(FakeRelay::default()), Fixture::new())
    }

    fn with(fake: Arc<FakeRelay>, fixture: Fixture) -> Rig {
        let problems: Arc<Mutex<Vec<RelayProblem>>> = Arc::default();
        let devices: Arc<Mutex<Vec<String>>> = Arc::default();
        let (noted, taken) = (problems.clone(), devices.clone());
        let relay = Relay::new(RelayOptions {
            url: fixture.info.relay.clone(),
            device: fixture.identity.device.clone(),
            api: fake.clone(),
            tokens: TokenStore::memory(),
            removals: RelayRemovals { file: None },
            removal_pause: Duration::from_millis(30),
            unpair_pause: Duration::from_millis(30),
            reconnect_pause: Duration::from_millis(20),
            repair_pause: Duration::from_millis(40),
            pro_pause: Duration::from_millis(600),
            down_pause: DownPause { first: Duration::from_millis(400), cap: Duration::from_secs(3), recheck: Duration::from_millis(50) },
            problems: Box::new(move |problem| noted.lock().unwrap().push(problem)),
            new_device: Box::new(move |device| taken.lock().unwrap().push(device.to_owned())),
        });
        let hub = Arc::new(Mutex::new(fixture.hub()));
        relay.attach(&hub);
        hub.lock().unwrap().attach_relay(Some(Arc::new(relay.clone())));
        Rig { fixture, fake, relay, hub, problems, devices }
    }

    /// A phone's request on a LAN socket, waiting for the press.
    fn lan_request(&self) -> (Phone, Arc<FakeConnection>) {
        let phone = Phone::new(&self.hub.lock().unwrap().new_code(&["192.168.1.20:47321".into()]).unwrap(), "iPhone Олега");
        let socket = FakeConnection::new();
        self.hub.lock().unwrap().received(phone.request(self.fixture.now()).0.as_bytes(), &dynamic(&socket));
        (phone, socket)
    }

    /// Paired on the LAN with the relay there; the pairing's relay id.
    fn paired(&self) -> (Phone, Arc<FakeConnection>, String) {
        let (mut phone, socket) = self.lan_request();
        decide(&self.hub, true, Duration::from_secs(3));
        assert_eq!(phone.open(socket.sent().last().unwrap()).t, MessageType::PairAccept);
        let relay = self.hub.lock().unwrap().pairings()[0].relay.clone().unwrap();
        wait_for(|| self.relay.is_open(&relay));
        (phone, socket, relay)
    }

    /// A phone's request dropped into the mailbox of the code just made.
    fn mailbox_request(&self, name: &str) -> Phone {
        let phone = Phone::new(&self.hub.lock().unwrap().new_code(&[]).unwrap(), name);
        self.fake.mailbox.lock().unwrap().push(sodium::base64url(&phone.request(self.fixture.now()).1));
        phone
    }

    fn pending(&self) -> bool {
        matches!(self.fixture.events().last(), Some(HubEvent::Pending(Some(_))))
    }
}

impl Drop for Rig {
    fn drop(&mut self) {
        self.relay.stop();
    }
}

#[test]
fn settings_and_notices() {
    assert_eq!(resolved(None).as_deref(), Some(BUILT_IN));
    assert_eq!(resolved(Some("")), None);
    assert_eq!(resolved(Some("  https://relay.example.org/// ")).as_deref(), Some("https://relay.example.org"));
    assert_eq!(resolved(Some("http://relay.example.org")), None);
    assert_eq!(usable(&format!("https://{}.org", "a".repeat(200))), None);
    assert_eq!(relay_notice(br#"{"p":"00","d":0}"#), None);
    assert_eq!(relay_notice(br#"{"relay":"presence","side":"phone","online":true}"#), Some(Some(RelayNotice { side: "phone".into(), online: true })));
    assert_eq!(relay_notice(br#"{"relay":"something new"}"#), Some(None));
    assert_eq!(relay_notice(br#"{"relay":"presence","side":"relay","online":true}"#), Some(None));
}

#[test]
fn the_device_is_registered_once_and_again_when_needed() {
    let rig = Rig::new();
    let first = rig.relay.ensure_device().unwrap();
    assert_eq!(rig.relay.ensure_device(), Some(first.clone()));
    assert_eq!(rig.fake.count("device"), 1);
    assert_eq!(first.header(), format!("Bearer 0123456789abcdef.{}", first.token));

    // The relay let the device go: a pairing's 401 registers it again, then the pairing.
    rig.fake.devices.lock().unwrap().clear();
    let target = RelayTarget { relay: "a".repeat(32), pairing: "b".repeat(32), phone: "c".repeat(16) };
    assert_eq!(rig.relay.register(&target), RelayRegistration::Registered);
    assert_eq!(rig.fake.log(), ["device 0123456789abcdef", "pairing 401", "device 0123456789abcdef", format!("pairing {}", target.relay).as_str()]);
    assert!(rig.devices.lock().unwrap().is_empty());
}

#[test]
fn a_taken_device_id_is_replaced() {
    let fake = Arc::new(FakeRelay::default());
    fake.taken_devices.lock().unwrap().insert("0123456789abcdef".into());
    let rig = Rig::with(fake, Fixture::new());
    let auth = rig.relay.ensure_device().unwrap();
    assert_ne!(auth.device, "0123456789abcdef");
    assert_eq!(*rig.devices.lock().unwrap(), [auth.device.clone()]);
    assert_eq!(rig.fake.count("device"), 2);
    // Away: nothing, and nothing kept.
    let away = Arc::new(FakeRelay::default());
    away.down.store(true, Ordering::Relaxed);
    assert_eq!(Rig::with(away, Fixture::new()).relay.ensure_device(), None);
}

#[test]
fn the_pairing_is_registered_before_pair_accept() {
    let rig = Rig::new();
    let (mut phone, socket) = rig.lan_request();
    let sent_before: Arc<Mutex<Vec<usize>>> = Arc::default();
    let (seen, lan) = (sent_before.clone(), socket.clone());
    *rig.fake.before_pairing.lock().unwrap() = Some(Box::new(move || seen.lock().unwrap().push(lan.sent().len())));
    decide(&rig.hub, true, Duration::from_secs(3));
    assert_eq!(*sent_before.lock().unwrap(), [0], "registered while nothing had been sent");
    assert_eq!(phone.open(&socket.sent()[0]).t, MessageType::PairAccept);
    let record = rig.hub.lock().unwrap().pairings()[0].clone();
    let relay = record.relay.clone().unwrap();
    assert!(rig.fake.pairings.lock().unwrap().contains_key(&relay));
    assert!(matches!(rig.fixture.events().last(), Some(HubEvent::Paired(_))));

    // The pairing's socket on the relay carries frames through the same hub.
    wait_for(|| rig.relay.is_open(&relay));
    let end = rig.fake.end(&relay).unwrap();
    end.send_to_hub(String::from_utf8(phone.frame("sync", sync_body(), None, rig.fixture.now())).unwrap());
    wait_for(|| !end.from_hub().is_empty());
    assert_eq!(phone.open(&end.from_hub()[0]).t, MessageType::State);
}

#[test]
fn a_lan_pairing_works_with_the_relay_away() {
    let fake = Arc::new(FakeRelay::default());
    fake.down.store(true, Ordering::Relaxed);
    let rig = Rig::with(fake, Fixture::new());
    let (mut phone, socket) = rig.lan_request();
    decide(&rig.hub, true, Duration::from_millis(200));
    assert_eq!(phone.open(&socket.sent()[0]).t, MessageType::PairAccept);
    assert!(matches!(rig.fixture.events().last(), Some(HubEvent::Paired(_))));
    assert!(rig.fake.pairings.lock().unwrap().is_empty());

    // The relay is back: the socket that didn't open has the pairing registered, then opens.
    let relay = rig.hub.lock().unwrap().pairings()[0].relay.clone().unwrap();
    rig.fake.down.store(false, Ordering::Relaxed);
    wait_for(|| rig.relay.is_open(&relay));
    assert!(rig.fake.pairings.lock().unwrap().contains_key(&relay));
}

#[test]
fn pairing_through_the_mailbox() {
    let rig = Rig::new();
    let mut phone = rig.mailbox_request("iPhone вне дома");
    rig.relay.watch_rendezvous();
    wait_for(|| rig.pending());
    decide(&rig.hub, true, Duration::from_secs(3));
    let record = match rig.fixture.events().last() {
        Some(HubEvent::Paired(record)) => record.clone(),
        other => panic!("{other:?}"),
    };
    // `pair.accept` came on the pairing's relay socket, after the registration.
    let end = rig.fake.end(record.relay.as_deref().unwrap()).unwrap();
    wait_for(|| !end.from_hub().is_empty());
    assert_eq!(phone.open(&end.from_hub()[0]).t, MessageType::PairAccept);
    assert_eq!(rig.hub.lock().unwrap().pairings().len(), 1);
}

#[test]
fn a_second_request_in_the_mailbox_is_a_conflict() {
    let rig = Rig::new();
    let first = rig.mailbox_request("Первый");
    rig.relay.watch_rendezvous();
    wait_for(|| rig.pending());
    // Another phone read the same code.
    let second = Phone::new(&super::super::pairing::pairing_url(&first.code).unwrap(), "Второй");
    rig.fake.mailbox.lock().unwrap().push(sodium::base64url(&second.request(rig.fixture.now()).1));
    wait_for(|| rig.fixture.events().contains(&HubEvent::Conflict));
    assert!(rig.hub.lock().unwrap().pairings().is_empty());
}

#[test]
fn a_mailbox_pairing_needs_the_relay() {
    // The relay refuses the pairing: nothing is kept.
    let rig = Rig::new();
    let _phone = rig.mailbox_request("iPhone");
    rig.relay.watch_rendezvous();
    wait_for(|| rig.pending());
    *rig.fake.pairing_status.lock().unwrap() = Some(409);
    decide(&rig.hub, true, Duration::from_secs(3));
    assert_eq!(rig.fixture.events().last(), Some(&HubEvent::Failed(RelayRegistration::Taken)));
    assert!(rig.hub.lock().unwrap().pairings().is_empty());
    assert!(rig.fixture.store().is_empty());
    assert!(matches!(rig.problems.lock().unwrap().as_slice(), [RelayProblem::Taken(_)]));

    // No relay at all.
    let fixture = Fixture::new();
    let mut hub = fixture.hub();
    let phone = Phone::new(&hub.new_code(&[]).unwrap(), "iPhone");
    hub.mailbox_request(&sodium::base64url(&phone.request(fixture.now()).1));
    hub.decide(true);
    assert_eq!(fixture.events().last(), Some(&HubEvent::Failed(RelayRegistration::Unreachable)));
    assert!(hub.pairings().is_empty());
}

fn waiting_push() -> PushBody {
    PushBody {
        kind: PushKind::Waiting,
        title: "Claude ждёт ответа — ClaudePult".into(),
        text: "Нужно ваше решение.".into(),
        computer: "C0FFEE00-0000-4000-8000-000000000001".into(),
        request: None,
        session: Some("6f1d0c4e-9d1b-4f43-8a52-1e4b2c3d4e5f".into()),
        run: None,
    }
}

#[test]
fn pushes_go_only_to_phones_that_are_away() {
    let rig = Rig::new();
    let (mut phone, socket, relay) = rig.paired();
    let pushes = || rig.fake.pushes.lock().unwrap().clone();

    // On the LAN: nothing to push.
    rig.hub.lock().unwrap().push(&waiting_push());
    std::thread::sleep(Duration::from_millis(60));
    assert!(pushes().is_empty());

    // Gone from the LAN and not on the relay: one push, sealed for this pairing and opened by the phone.
    rig.hub.lock().unwrap().closed(&*dynamic(&socket));
    rig.hub.lock().unwrap().push(&waiting_push());
    wait_for(|| pushes().len() == 1);
    let (to, kind, collapse, sealed) = pushes().remove(0);
    assert_eq!((to, kind, collapse.len()), (relay.clone(), PushKind::Waiting, 32));
    let keys = phone.keys_ready();
    assert_eq!(sealed.p, keys.pairing);
    let padded = sodium::aead_decrypt(&sodium::from_base64url(&sealed.c).unwrap(), &push_additional_data(&sealed.p), &sodium::from_base64url(&sealed.n).unwrap(), &keys.rx).unwrap();
    let message = String::from_utf8(sodium::unpad(&padded, padded.len()).unwrap()).unwrap();
    assert!(message.contains(r#""t":"push""#) && message.contains("Нужно ваше решение."), "{message}");

    // On the relay: it hears there, no push.
    rig.fake.end(&relay).unwrap().send_to_hub(r#"{"relay":"presence","side":"phone","online":true}"#);
    wait_for(|| rig.relay.is_phone_online(&relay));
    rig.hub.lock().unwrap().push(&waiting_push());
    std::thread::sleep(Duration::from_millis(60));
    assert_eq!(pushes().len(), 1);

    // The phone switched this kind off.
    rig.fake.end(&relay).unwrap().send_to_hub(r#"{"relay":"presence","side":"phone","online":false}"#);
    wait_for(|| !rig.relay.is_phone_online(&relay));
    let prefs = super::super::encoding::Out::object(vec![("events", super::super::encoding::Out::object(vec![("waiting", super::super::encoding::Out::Bool(false))]))]);
    let frame = phone.frame("push.prefs", prefs, None, rig.fixture.now());
    rig.hub.lock().unwrap().received(&frame, &dynamic(&FakeConnection::new()));
    assert_eq!(rig.hub.lock().unwrap().pairings()[0].push.as_ref().map(|p| p.allows("waiting", 12)), Some(false));
}

#[test]
fn unpairing_removes_the_pairing_on_the_relay() {
    let rig = Rig::new();
    let (mut phone, _socket, relay) = rig.paired();
    let end = rig.fake.end(&relay).unwrap();
    // The phone is on the relay too: its `unpair` goes there before the pairing is removed.
    end.send_to_hub(String::from_utf8(phone.frame("sync", sync_body(), None, rig.fixture.now())).unwrap());
    wait_for(|| !end.from_hub().is_empty());
    *rig.fake.remove_status.lock().unwrap() = Some(500);
    let pairing = rig.hub.lock().unwrap().pairings()[0].pairing.clone();
    rig.hub.lock().unwrap().unpair(&pairing);
    wait_for(|| end.from_hub().len() == 2);
    assert_eq!(phone.open(&end.from_hub()[1]).t, MessageType::Unpair);

    // The relay didn't confirm: kept and tried again until it does.
    wait_for(|| rig.fake.count("remove") >= 2);
    assert_eq!(rig.relay.pending_removals(), [relay.clone()]);
    assert!(!rig.relay.is_open(&relay));
    *rig.fake.remove_status.lock().unwrap() = None;
    wait_for(|| rig.relay.pending_removals().is_empty());
    assert!(rig.fake.pairings.lock().unwrap().is_empty());
}

#[test]
fn a_full_relay_takes_the_pairing_once_another_is_removed() {
    let rig = Rig::new();
    let target = RelayTarget { relay: "a".repeat(32), pairing: "b".repeat(32), phone: "c".repeat(16) };
    *rig.fake.pairing_status.lock().unwrap() = Some(429);
    assert_eq!(rig.relay.register(&target), RelayRegistration::Full);
    assert_eq!(*rig.problems.lock().unwrap(), [RelayProblem::Full(target.pairing.clone())]);
    *rig.fake.pairing_status.lock().unwrap() = None;
    // Another pairing goes: the refused one is registered and opened.
    rig.relay.disconnect(&"d".repeat(32));
    wait_for(|| rig.relay.is_open(&target.relay));
    assert_eq!(rig.problems.lock().unwrap().last(), Some(&RelayProblem::Cleared(target.pairing.clone())));
}

// The real client against a small server on this computer

fn answer(stream: &mut TcpStream, status: &str, body: &str) {
    let _ = write!(stream, "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
}

/// One connection: a WebSocket for an upgrade (checked for the subprotocols), else one HTTP answer.
fn serve(mut stream: TcpStream, seen: &Mutex<Vec<String>>) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let mut head = vec![0u8; 8192];
    let mut length = 0;
    for _ in 0..200 {
        length = stream.peek(&mut head).unwrap_or(0);
        if head[..length].windows(4).any(|w| w == b"\r\n\r\n") {
            break;
        }
        std::thread::sleep(Duration::from_millis(5));
    }
    let text = String::from_utf8_lossy(&head[..length]).to_string();
    let line = text.lines().next().unwrap_or_default().to_owned();
    let header = |name: &str| text.lines().find_map(|l| l.split_once(':').filter(|(key, _)| key.eq_ignore_ascii_case(name)).map(|(_, value)| value.trim().to_owned()));
    if header("Upgrade").is_some() {
        seen.lock().unwrap().push(format!("{line} | {}", header("Sec-WebSocket-Protocol").unwrap_or_default()));
        let accepted = tungstenite::accept_hdr(stream, |_: &tungstenite::handshake::server::Request, mut response: tungstenite::handshake::server::Response| {
            response.headers_mut().insert("Sec-WebSocket-Protocol", "aihb.v1".parse().unwrap());
            Ok(response)
        });
        let Ok(mut socket) = accepted else { return };
        let _ = socket.send(tungstenite::Message::text(r#"{"relay":"presence","side":"phone","online":true}"#));
        // What the hub sends comes back, as a phone on the relay would answer.
        while let Ok(message) = socket.read() {
            if let tungstenite::Message::Text(text) = message {
                let _ = socket.send(tungstenite::Message::text(format!("echo {text}")));
            }
        }
        return;
    }
    // The whole request, then one answer.
    let split = text.find("\r\n\r\n").map_or(length, |at| at + 4);
    let wanted = split + header("Content-Length").and_then(|v| v.parse::<usize>().ok()).unwrap_or(0);
    let mut request = vec![0u8; wanted];
    let _ = stream.read_exact(&mut request);
    let body = String::from_utf8_lossy(&request[split.min(wanted)..]).to_string();
    seen.lock().unwrap().push(format!("{line} | {} | {body}", header("Authorization").unwrap_or_default()));
    let authorized = header("Authorization").as_deref() == Some("Bearer 0123456789abcdef.tok");
    match line.split(' ').take(2).collect::<Vec<_>>().as_slice() {
        ["POST", "/v1/devices"] => answer(&mut stream, "201 Created", r#"{"token":"tok"}"#),
        [_, _] if !authorized => answer(&mut stream, "401 Unauthorized", ""),
        ["GET", "/v1/devices/me"] => answer(&mut stream, "204 No Content", ""),
        ["GET", path] if path.starts_with("/v1/rendezvous/") => answer(&mut stream, "200 OK", r#"{"sealed":["YWJj","ZGVm"]}"#),
        ["POST", "/v1/pairings"] => answer(&mut stream, "201 Created", "{}"),
        ["POST", path] if path.ends_with("/push") => answer(&mut stream, "202 Accepted", ""),
        ["DELETE", path] if path.starts_with("/v1/pairings/") => answer(&mut stream, "204 No Content", ""),
        _ => answer(&mut stream, "404 Not Found", ""),
    }
}

#[test]
fn the_real_client_talks_to_a_relay() {
    let listener = TcpListener::bind(("127.0.0.1", 0)).unwrap();
    let url = format!("http://127.0.0.1:{}", listener.local_addr().unwrap().port());
    let seen: Arc<Mutex<Vec<String>>> = Arc::default();
    let log = seen.clone();
    std::thread::spawn(move || {
        for stream in listener.incoming().flatten() {
            let log = log.clone();
            std::thread::spawn(move || serve(stream, &log));
        }
    });
    let api = HttpApi::default();
    assert_eq!(api.register_device(&url, "0123456789abcdef"), DeviceResult::Token("tok".into()));
    let auth = RelayAuth { url: url.clone(), device: "0123456789abcdef".into(), token: "tok".into() };
    let stranger = RelayAuth { token: "other".into(), ..auth.clone() };
    assert_eq!(api.check_device(&auth), DeviceCheck::Known);
    assert_eq!(api.check_device(&stranger), DeviceCheck::Unknown);
    assert_eq!(api.read_rendezvous(&auth, "00ff"), (200, vec!["YWJj".to_owned(), "ZGVm".to_owned()]));
    assert_eq!(api.read_rendezvous(&stranger, "00ff"), (401, Vec::new()));
    let target = RelayTarget { relay: "a".repeat(32), pairing: "b".repeat(32), phone: "c".repeat(16) };
    assert_eq!(api.register_pairing(&auth, &target), (201, RelayRegistration::Registered));
    let sealed = SealedPush { p: target.pairing.clone(), n: "bm9uY2U".into(), c: "Y2lwaGVy".into() };
    assert_eq!(api.send_push(&auth, &target.relay, PushKind::Run, "0f0f", &sealed), (202, PushOutcome::Sent));
    assert_eq!(api.remove_pairing(&auth, &target.relay), 204);
    // Nobody listens there.
    let nowhere = RelayAuth { url: "http://127.0.0.1:1".into(), ..auth.clone() };
    assert_eq!(api.remove_pairing(&nowhere, &target.relay), 0);
    assert!(api.socket(&nowhere, &target.relay).is_err());

    let requests = seen.lock().unwrap().clone();
    assert_eq!(requests[0], format!(r#"POST /v1/devices HTTP/1.1 |  | {{"device":"0123456789abcdef","platform":"{}"}}"#, if cfg!(windows) { "windows" } else { "linux" }));
    assert!(requests.contains(&format!(r#"POST /v1/pairings HTTP/1.1 | Bearer 0123456789abcdef.tok | {{"relay":"{}","pairing":"{}","phone":"{}"}}"#, target.relay, target.pairing, target.phone)), "{requests:?}");
    assert!(
        requests.contains(&format!(r#"POST /v1/pairings/{}/push HTTP/1.1 | Bearer 0123456789abcdef.tok | {{"kind":"run","collapse":"0f0f","sealed":{{"p":"{}","n":"bm9uY2U","c":"Y2lwaGVy"}}}}"#, target.relay, target.pairing)),
        "{requests:?}"
    );

    // The pairing's socket: the subprotocols go out, the notice and what the other side sends come in.
    let mut socket = api.socket(&auth, &target.relay).ok().expect("a socket");
    let mut read = || loop {
        match socket.read() {
            SocketRead::Text(text) => break text,
            SocketRead::Nothing => {}
            SocketRead::Closed(_) => panic!("closed"),
        }
    };
    assert_eq!(read(), r#"{"relay":"presence","side":"phone","online":true}"#);
    assert!(socket.send("привет"));
    let mut read = || loop {
        match socket.read() {
            SocketRead::Text(text) => break text,
            SocketRead::Nothing => {}
            SocketRead::Closed(_) => panic!("closed"),
        }
    };
    assert_eq!(read(), "echo привет");
    socket.close();
    assert!(seen.lock().unwrap().contains(&format!("GET /v1/pairings/{} HTTP/1.1 | aihb.v1, aihb.auth.0123456789abcdef.tok", target.relay)), "{:?}", seen.lock().unwrap());
}

/// A line the relay closes is opened again, and the hub forgets the closed one.
#[test]
fn a_closed_socket_is_opened_again() {
    let rig = Rig::new();
    let (_phone, _socket, relay) = rig.paired();
    let first = rig.fake.end(&relay).unwrap();
    first.closed.store(true, Ordering::Relaxed);
    wait_for(|| rig.fake.end(&relay).is_some_and(|end| !Arc::ptr_eq(&end, &first)) && rig.relay.is_open(&relay));
}

/// A pairing the relay closes for Pro (4402) is left alone for the long pause, and nothing is repaired: the device and
/// the pairing are fine.
#[test]
fn a_pairing_refused_for_pro_waits() {
    let rig = Rig::new();
    let (_phone, _socket, relay) = rig.paired();
    *rig.fake.close_new.lock().unwrap() = Some(PRO_REQUIRED);
    let first = rig.fake.end(&relay).unwrap();
    first.closed.store(true, Ordering::Relaxed);
    wait_for(|| !Arc::ptr_eq(&rig.fake.end(&relay).unwrap(), &first));
    let (sockets, pairings) = (rig.fake.count("socket"), rig.fake.count("pairing"));
    std::thread::sleep(Duration::from_millis(250));
    assert_eq!((rig.fake.count("socket"), rig.fake.count("pairing")), (sockets, pairings), "no try and no repair");
    *rig.fake.close_new.lock().unwrap() = None;
    wait_for(|| rig.relay.is_open(&relay));
}

/// A relay that answers 500 to the upgrade is left out for the pause, without repairs, and found again after it.
#[test]
fn a_relay_that_is_down_is_left_out() {
    let rig = Rig::new();
    let (_phone, _socket, relay) = rig.paired();
    *rig.fake.socket_status.lock().unwrap() = Some(SocketRefusal { status: 500, retry_after: None });
    let (sockets, pairings) = (rig.fake.count("socket"), rig.fake.count("pairing"));
    rig.fake.end(&relay).unwrap().closed.store(true, Ordering::Relaxed);
    wait_for(|| rig.fake.count("socket") == sockets + 1);
    std::thread::sleep(Duration::from_millis(200));
    assert_eq!((rig.fake.count("socket"), rig.fake.count("pairing")), (sockets + 1, pairings));
    *rig.fake.socket_status.lock().unwrap() = None;
    wait_for(|| rig.relay.is_open(&relay));
}

/// A token that can't be read now is not a missing one: nothing is registered anew.
#[test]
fn an_unreadable_token_registers_nothing() {
    let fake = Arc::new(FakeRelay::default());
    // A folder where the token's file should be: there, and not readable as one.
    let folder = std::env::temp_dir().join(format!("relay-token-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let options = |tokens| RelayOptions { api: fake.clone(), tokens, removals: RelayRemovals { file: None }, ..RelayOptions::standard("https://relay.example", "0123456789abcdef", Box::new(|_| {}), Box::new(|_| {})) };
    assert_eq!(Relay::new(options(TokenStore::File(folder.clone()))).ensure_device(), None);
    assert_eq!(fake.count("device"), 0);
    assert!(Relay::new(options(TokenStore::File(folder.join("none")))).ensure_device().is_some(), "a missing one registers");
    std::fs::remove_dir_all(folder).unwrap();
}

/// Off unless `AIHB_RELAY_LIVE` names a relay (`https://…`): the real client over TLS, as a device the relay doesn't
/// know — every call is refused, and nothing is made there.
#[test]
fn a_real_relay_refuses_a_stranger() {
    let Some(url) = std::env::var("AIHB_RELAY_LIVE").ok().and_then(|url| usable(&url)) else { return };
    let api = HttpApi::default();
    let stranger = RelayAuth { url, device: "0000000000000000".into(), token: "not-a-token".into() };
    assert_eq!(api.check_device(&stranger), DeviceCheck::Unknown);
    assert_eq!(api.read_rendezvous(&stranger, &"0".repeat(32)).0, 401);
    assert_eq!(api.remove_pairing(&stranger, &"0".repeat(32)), 401);
    // The WebSocket got through TLS to the relay, which refused the upgrade itself.
    let refused = super::super::relay::open_socket(&stranger, &"0".repeat(32)).err().map(|refusal| refusal.status);
    assert!(matches!(refused, Some(401 | 403 | 404)), "{refused:?}");
}
