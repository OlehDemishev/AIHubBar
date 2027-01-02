//! This computer as the controller of another hub (the Mac's `MobileLinkTests`), against the real hub: over its real
//! server on this computer, then through a relay that is a pair of queues.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicBool, AtomicI64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use super::super::encoding::Out;
use super::super::hub::{decide, next_connection_id, Connection, Hub, HubEvent};
use super::super::lan::LanServer;
use super::super::link::{cut_to_bytes, ControllerInfo, LinkRecord, LinkStore};
use super::super::link_client::{LinkClient, LinkEvent, LinkFailure, LinkOptions, Route, Timing};
use super::super::messages::MessageType;
use super::super::pairing::Platform;
use super::super::push::{PushKind, SealedPush};
use super::super::relay::*;
use super::Fixture;

/// Longer than the hub tests' own: a refused port takes Windows two seconds, and a try begun as a server stops waits out
/// `lan_wait` before the next one.
#[track_caller]
fn wait_for(condition: impl Fn() -> bool) {
    let until = Instant::now() + Duration::from_secs(20);
    while !condition() {
        assert!(Instant::now() < until, "timed out");
        std::thread::sleep(Duration::from_millis(10));
    }
}

/// A free port the system doesn't hand out by itself (those begin at 32768): one it gave would go to the next program
/// asking before the server here opens it.
fn quiet_port() -> u16 {
    let first = std::process::id() % 9000;
    (0..9000).map(|step| 21_000 + ((first + step) % 9000) as u16).find(|port| std::net::TcpListener::bind(("127.0.0.1", *port)).is_ok()).unwrap()
}

/// A relay of queues between one hub and its controller; the real relay only moves the same text.
#[derive(Default)]
struct Pipe {
    hub: Mutex<Option<Arc<Mutex<Hub>>>>,
    /// relay id → what waits for the controller, and the hub's end.
    lines: Mutex<HashMap<String, Arc<End>>>,
    removed: Mutex<Vec<String>>,
}

struct End {
    id: u64,
    to_controller: Mutex<VecDeque<String>>,
}

impl Connection for End {
    fn id(&self) -> u64 {
        self.id
    }

    fn send(&self, text: String) {
        self.to_controller.lock().unwrap().push_back(text);
    }

    fn close(&self, _code: u16, _reason: &str) {}

    fn is_relay(&self) -> bool {
        true
    }
}

impl Pipe {
    fn end(&self, relay: &str) -> Arc<End> {
        let new = || Arc::new(End { id: next_connection_id(), to_controller: Mutex::default() });
        self.lines.lock().unwrap().entry(relay.to_owned()).or_insert_with(new).clone()
    }
}

/// The hub's side of it.
struct HubSide(Arc<Pipe>);

impl RelayRoute for HubSide {
    fn register(&self, _target: &RelayTarget) -> RelayRegistration {
        RelayRegistration::Registered
    }

    fn open(&self, target: &RelayTarget) {
        self.0.end(&target.relay);
    }

    fn connect(&self, target: &RelayTarget) -> Option<Arc<dyn Connection>> {
        Some(self.0.end(&target.relay))
    }

    fn disconnect(&self, _relay: &str) {}

    fn is_phone_online(&self, _relay: &str) -> bool {
        true
    }

    fn push(&self, _relay: &str, _kind: PushKind, _collapse: String, _sealed: SealedPush) {}
}

/// The controller's side.
struct ControllerSide(Arc<Pipe>);

struct ControllerSocket {
    end: Arc<End>,
    hub: Arc<Mutex<Hub>>,
}

impl RelaySocket for ControllerSocket {
    fn read(&mut self) -> SocketRead {
        match self.end.to_controller.lock().unwrap().pop_front() {
            Some(text) => SocketRead::Text(text),
            None => {
                std::thread::sleep(Duration::from_millis(2));
                SocketRead::Nothing
            }
        }
    }

    fn send(&mut self, text: &str) -> bool {
        let end: Arc<dyn Connection> = self.end.clone();
        self.hub.lock().unwrap().received(text.as_bytes(), &end);
        true
    }

    fn close(&mut self) {}
}

impl RelayApi for ControllerSide {
    fn register_device(&self, _url: &str, _device: &str) -> DeviceResult {
        DeviceResult::Unreachable
    }

    fn check_device(&self, _auth: &RelayAuth) -> DeviceCheck {
        DeviceCheck::Known
    }

    fn read_rendezvous(&self, _auth: &RelayAuth, _rendezvous: &str) -> (u16, Vec<String>) {
        (200, Vec::new())
    }

    fn post_rendezvous(&self, _auth: &RelayAuth, rendezvous: &str, sealed: &str) -> u16 {
        let hub = self.0.hub.lock().unwrap().clone().unwrap();
        let mut hub = hub.lock().unwrap();
        assert_eq!(hub.open_rendezvous().as_deref(), Some(rendezvous));
        hub.mailbox_request(sealed);
        201
    }

    fn register_pairing(&self, _auth: &RelayAuth, _target: &RelayTarget) -> (u16, RelayRegistration) {
        (0, RelayRegistration::Unreachable)
    }

    fn remove_pairing(&self, _auth: &RelayAuth, relay: &str) -> u16 {
        self.0.removed.lock().unwrap().push(relay.to_owned());
        204
    }

    fn send_push(&self, _auth: &RelayAuth, _relay: &str, _kind: PushKind, _collapse: &str, _sealed: &SealedPush) -> (u16, PushOutcome) {
        (0, PushOutcome::Unreachable)
    }

    fn socket(&self, _auth: &RelayAuth, relay: &str) -> Result<Box<dyn RelaySocket>, SocketRefusal> {
        // As the relay: a pairing nobody registered is 404.
        let known = self.0.lines.lock().unwrap().get(relay).cloned();
        let end = known.ok_or(SocketRefusal { status: 404, retry_after: None })?;
        end.to_controller.lock().unwrap().push_front(r#"{"relay":"presence","side":"hub","online":true}"#.into());
        Ok(Box::new(ControllerSocket { end, hub: self.0.hub.lock().unwrap().clone().unwrap() }))
    }
}

struct Rig {
    fixture: Fixture,
    hub: Arc<Mutex<Hub>>,
    pipe: Arc<Pipe>,
    client: LinkClient,
    events: Arc<Mutex<Vec<LinkEvent>>>,
    digits: Arc<Mutex<String>>,
}

const OWN: &str = "C0FFEE00-0000-4000-8000-000000000009";

impl Rig {
    fn new() -> Rig {
        let fixture = Fixture::new();
        let hub = Arc::new(Mutex::new(fixture.hub()));
        let pipe = Arc::new(Pipe::default());
        *pipe.hub.lock().unwrap() = Some(hub.clone());
        hub.lock().unwrap().attach_relay(Some(Arc::new(HubSide(pipe.clone()))));
        let events: Arc<Mutex<Vec<LinkEvent>>> = Arc::default();
        let client = Rig::client(&fixture, &pipe, &events, OWN);
        Rig { fixture, hub, pipe, client, events, digits: Arc::default() }
    }

    fn client(fixture: &Fixture, pipe: &Arc<Pipe>, events: &Arc<Mutex<Vec<LinkEvent>>>, computer: &str) -> LinkClient {
        let (relay, computer, noted, clock): (String, String, _, Arc<AtomicI64>) = (fixture.info.relay.clone(), computer.to_owned(), events.clone(), fixture.clock.clone());
        LinkClient::new(LinkOptions {
            store: LinkStore::new(fixture.folder.join("Links"), "PC-B".into()),
            api: Arc::new(ControllerSide(pipe.clone())),
            me: Box::new(move || {
                Some(ControllerInfo {
                    device: "1122334455667788".into(),
                    name: "RedmiBook Олега".into(),
                    app: "0.1.17".into(),
                    computer: computer.clone(),
                    platform: Platform::Windows,
                    model: "PC".into(),
                })
            }),
            auth: Box::new(move || Some(RelayAuth { url: relay.clone(), device: "1122334455667788".into(), token: "t".into() })),
            now: Box::new(move || clock.load(Ordering::Relaxed)),
            timing: Timing {
                lan_wait: Duration::from_secs(2),
                lan_retry: Duration::from_millis(50),
                ping_every: Duration::from_millis(100),
                ping_wait: Duration::from_secs(5),
                pair_wait: Duration::from_secs(20),
                retry: Duration::from_millis(20),
                unpair_pause: Duration::from_millis(20),
                ..Timing::default()
            },
            events: Box::new(move |event| noted.lock().unwrap().push(event)),
        })
    }

    /// Pairs with the hub's new code; the person there presses `accept` once the digits are the same.
    fn pair(&self, lan: &[String], accept: bool) -> Result<LinkRecord, LinkFailure> {
        let url = self.hub.lock().unwrap().new_code(lan).unwrap();
        std::thread::scope(|scope| {
            let pairing = scope.spawn(|| self.client.pair(&url, &|digits| *self.digits.lock().unwrap() = digits.to_owned(), &AtomicBool::new(false)));
            let pending = || {
                self.fixture.events().iter().rev().find_map(|event| match event {
                    HubEvent::Pending(pending) => Some(pending.clone()),
                    _ => None,
                })
            };
            wait_for(|| pending().flatten().is_some() && !self.digits.lock().unwrap().is_empty());
            let pending = pending().flatten().unwrap();
            assert_eq!(pending.digits, *self.digits.lock().unwrap());
            assert_eq!((pending.platform, pending.name.as_str()), (Platform::Windows, "RedmiBook Олега"));
            decide(&self.hub, accept, Duration::from_secs(3));
            pairing.join().unwrap()
        })
    }

    fn rev(&self, pairing: &str) -> Option<i64> {
        self.client.state(pairing).and_then(|state| state.rev)
    }
}

impl Drop for Rig {
    fn drop(&mut self) {
        self.client.stop();
    }
}

#[test]
fn links_in_this_network_and_sees_the_other_computer() {
    let rig = Rig::new();
    let server = LanServer::start(rig.hub.clone(), 0, true, None).unwrap();
    let link = rig.pair(&[format!("127.0.0.1:{}", server.port())], true).unwrap();
    assert_eq!((link.hub.name.as_str(), link.hub.computer.as_str()), ("RedmiBook", "C0FFEE00-0000-4000-8000-000000000001"));
    assert!(rig.events.lock().unwrap().contains(&LinkEvent::Linked(link.clone())));
    wait_for(|| rig.rev(&link.pairing).is_some());
    let state = rig.client.state(&link.pairing).unwrap();
    assert!(state.online && state.route == Some(Route::Lan));
    assert_eq!(state.items("computers").count(), 1);

    // A request and the hub's answer to it; longer than the pings, which the hub answers.
    std::thread::sleep(Duration::from_millis(300));
    let body = Out::object(vec![("session", Out::str("6f1d0c4e-9d1b-4f43-8a52-1e4b2c3d4e5f"))]);
    let reply = rig.client.request(MessageType::SessionLog, body, &link.pairing, Duration::from_secs(5));
    assert!(reply.is_some_and(|reply| reply.re.is_some()));
    assert!(!rig.client.answer("no-such-request", true, None, &link.pairing));

    // A patch on the state it has is laid over it; one on another is answered with a whole `sync`.
    let rev = rig.rev(&link.pairing).unwrap();
    let put = |id: &str| Out::object(vec![("op", Out::str("put")), ("c", Out::str("sessions")), ("v", Out::object(vec![("id", Out::str(id))]))]);
    let patch = |base: i64, rev: i64, op: Out| Out::object(vec![("rev", Out::Integer(rev)), ("base", Out::Integer(base)), ("ops", Out::Array(vec![op]))]);
    rig.hub.lock().unwrap().broadcast(MessageType::Patch, patch(rev, rev + 7, put("s1")));
    wait_for(|| rig.rev(&link.pairing) == Some(rev + 7));
    assert_eq!(rig.client.state(&link.pairing).unwrap().items("sessions").count(), 1);
    rig.hub.lock().unwrap().broadcast(MessageType::Patch, patch(rev + 90, rev + 91, put("s2")));
    wait_for(|| rig.rev(&link.pairing) == Some(rev));

    // Kept for the next start, and gone from both sides once the other computer unlinks it.
    assert_eq!(LinkStore::new(rig.fixture.folder.join("Links"), "PC-B".into()).load_all().records.len(), 1);
    rig.hub.lock().unwrap().unpair(&link.pairing);
    wait_for(|| rig.events.lock().unwrap().contains(&LinkEvent::Unpaired(link.pairing.clone())));
    assert!(rig.client.links().is_empty() && LinkStore::new(rig.fixture.folder.join("Links"), "PC-B".into()).is_empty());
    server.stop();
}

#[test]
fn links_through_the_relay_and_goes_over_to_this_network() {
    let rig = Rig::new();
    // An address nothing answers on yet: the relay carries the pairing and the link.
    let port = quiet_port();
    let link = rig.pair(&[format!("127.0.0.1:{port}")], true).unwrap();
    wait_for(|| rig.rev(&link.pairing).is_some());
    let state = rig.client.state(&link.pairing).unwrap();
    assert!(state.online && state.route == Some(Route::Relay));
    // The other computer comes into this network.
    let server = LanServer::start(rig.hub.clone(), port, true, None).unwrap();
    assert_eq!(server.port(), port, "another program took the port");
    wait_for(|| rig.client.state(&link.pairing).is_some_and(|state| state.online && state.route == Some(Route::Lan)));
    server.stop();
    wait_for(|| rig.client.state(&link.pairing).is_some_and(|state| state.online && state.route == Some(Route::Relay)));

    rig.client.unpair(&link.pairing);
    wait_for(|| rig.pipe.removed.lock().unwrap().contains(&link.relay_id) && rig.hub.lock().unwrap().pairings().is_empty());
    assert!(rig.client.links().is_empty() && rig.client.state(&link.pairing).is_none());
}

#[test]
fn a_refusal_and_a_wrong_code_link_nothing() {
    let rig = Rig::new();
    let server = LanServer::start(rig.hub.clone(), 0, true, None).unwrap();
    assert_eq!(rig.pair(&[format!("127.0.0.1:{}", server.port())], false), Err(LinkFailure::Refused("declined".into())));
    server.stop();
    let pair = |url: &str| rig.client.pair(url, &|_| panic!("nothing was sent"), &AtomicBool::new(false));
    assert_eq!(pair("https://example.com"), Err(LinkFailure::BadCode));
    let url = rig.hub.lock().unwrap().new_code(&[]).unwrap();
    rig.fixture.advance(301);
    assert_eq!(pair(&url), Err(LinkFailure::Expired));
    assert!(rig.client.links().is_empty() && rig.hub.lock().unwrap().pairings().is_empty());
}

#[test]
fn a_cancelled_pairing_ends_at_once() {
    let rig = Rig::new();
    let url = rig.hub.lock().unwrap().new_code(&[]).unwrap();
    let cancelled = AtomicBool::new(false);
    assert_eq!(rig.client.pair(&url, &|_| cancelled.store(true, Ordering::Relaxed), &cancelled), Err(LinkFailure::Cancelled));
}

#[test]
fn names_are_cut_to_whole_characters() {
    assert_eq!(cut_to_bytes(" Ноутбук\n ", 128), "Ноутбук");
    assert_eq!(cut_to_bytes("Ноутбук", 5), "Но");
    assert_eq!(cut_to_bytes(" \n", 128), "?");
}
