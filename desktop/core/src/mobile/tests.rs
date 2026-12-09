//! Every case of the mobile protocol's test vectors (`AIHubBarTests/Fixtures/mobile-protocol-v1.json`, the same file
//! the Mac's `MobileProtocolTests` reads; test keys only), as the Mac's tests run them.

use serde_json::Value;

use super::encoding::{hex, safe_integer, unhex, Out};
use super::frame::{additional_data, open_frame, pad, parse_frame, seal_frame, unpad, FrameReceiver, ReplayWindow, BUCKETS};
use super::messages::{check_command_time, hub_command, parse_message, pair_accept, unknown_reply, Envelope, HubCommand, Message, MessageType, PairAcceptBody};
use super::pairing::*;
use super::store::{PairingRecord, PairingSession, PairingStore, Phone};
use super::{sodium, Failure, Refusal, MAX_SAFE_INTEGER};

const VECTORS: &str = include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../../AIHubBarTests/Fixtures/mobile-protocol-v1.json"));

fn vectors() -> Value {
    serde_json::from_str(VECTORS).expect("the vectors are JSON")
}

fn at<'a>(root: &'a Value, path: &[&str]) -> &'a Value {
    path.iter().fold(root, |value, key| value.get(key).unwrap_or(&Value::Null))
}

fn s(value: &Value) -> &str {
    value.as_str().unwrap_or_default()
}

fn int(value: &Value) -> i64 {
    safe_integer(value).unwrap_or_default()
}

fn b64(value: &Value) -> Vec<u8> {
    sodium::from_base64url(s(value)).unwrap_or_default()
}

fn pair(v: &Value, name: &str) -> KeyPair {
    KeyPair { public_key: b64(at(v, &["keys", name, "public"])), secret_key: b64(at(v, &["keys", name, "private"])) }
}

fn secret(v: &Value) -> Vec<u8> {
    b64(at(v, &["pairing", "code", "secret"]))
}

fn expires(v: &Value) -> i64 {
    int(at(v, &["pairing", "code", "expires"]))
}

fn hub_keys(v: &Value) -> SessionKeys {
    hub_session_keys(&pair(v, "hub"), &pair(v, "phone").public_key, &secret(v)).unwrap()
}

fn phone_keys(v: &Value) -> SessionKeys {
    phone_session_keys(&pair(v, "phone"), &pair(v, "hub").public_key, &secret(v)).unwrap()
}

fn cases<'a>(v: &'a Value, path: &[&str], count: usize) -> &'a Vec<Value> {
    let list = at(v, path).as_array().unwrap_or_else(|| panic!("{path:?} is a list"));
    assert_eq!(list.len(), count, "{path:?}");
    list
}

fn code_of<T>(result: Result<T, Refusal>) -> &'static str {
    result.err().map(Refusal::code).unwrap_or("ok")
}

// Keys

#[test]
fn keys_from_seeds() {
    let v = vectors();
    assert_eq!(int(&v["protocol"]), 1);
    for name in ["hub", "phone", "other_hub"] {
        let made = KeyPair::from_seed(&unhex(s(at(&v, &["keys", name, "seed_hex"]))).unwrap()).unwrap();
        assert_eq!(made, pair(&v, name), "{name}");
    }
    let second = KeyPair::from_seed(&unhex(s(at(&v, &["pairing", "second_phone", "seed_hex"]))).unwrap()).unwrap();
    assert_eq!(second.public_key, b64(at(&v, &["pairing", "second_phone", "public"])));
}

#[test]
fn public_key_from_a_stored_secret_key() {
    let v = vectors();
    let hub = pair(&v, "hub");
    assert_eq!(KeyPair::from_secret_key(&hub.secret_key).unwrap().public_key, hub.public_key);
    assert!(KeyPair::from_secret_key(&[1, 2, 3]).is_none());
}

// The QR code

fn pairing_code(value: &Value) -> PairingCode {
    PairingCode {
        hub: s(&value["hub"]).to_owned(),
        hub_key: b64(&value["hub_key"]),
        secret: b64(&value["secret"]),
        expires: int(&value["expires"]),
        name: s(&value["name"]).to_owned(),
        relay: s(&value["relay"]).to_owned(),
        lan: value["lan"].as_array().map(|l| l.iter().map(|x| s(x).to_owned()).collect()).unwrap_or_default(),
    }
}

#[test]
fn pairing_url_byte_for_byte() {
    let v = vectors();
    let code = pairing_code(at(&v, &["pairing", "code"]));
    let url = s(at(&v, &["pairing", "url"]));
    assert_eq!(parse_pairing_url(url).unwrap(), code);
    assert_eq!(pairing_url(&code).unwrap(), url);
}

#[test]
fn accepted_and_refused_urls() {
    let v = vectors();
    for item in cases(&v, &["pairing", "accept_urls"], 2) {
        assert_eq!(parse_pairing_url(s(&item["url"])).unwrap(), pairing_code(&item["code"]), "{}", s(&item["why"]));
    }
    for item in cases(&v, &["pairing", "refuse_urls"], 9) {
        assert_eq!(code_of(parse_pairing_url(s(&item["url"]))), s(&item["code"]), "{}", s(&item["why"]));
    }
}

#[test]
fn hub_makes_a_code_it_can_read() {
    let v = vectors();
    let lan = vec!["192.168.1.20:47321".to_owned()];
    let (code, url) = OpenCode::make("0123456789abcdef", pair(&v, "hub"), "RedmiBook Олега", "https://relay.example", &lan, 1_764_420_000).unwrap();
    let parsed = parse_pairing_url(&url).unwrap();
    assert_eq!(parsed.secret, code.secret);
    assert_eq!(parsed.secret.len(), 32);
    assert_eq!((parsed.expires, code.expires), (1_764_420_300, 1_764_420_300));
    assert!(url.contains("&e=1764420300&"));
}

// Derived values

#[test]
fn derived_values() {
    let v = vectors();
    let (hub, phone, secret) = (pair(&v, "hub"), pair(&v, "phone"), secret(&v));
    assert_eq!(rendezvous(&secret), s(at(&v, &["pairing", "rendezvous"])));
    assert_eq!(sodium::base64url(&proof(&secret, &phone.public_key)), s(at(&v, &["pairing", "proof"])));
    assert_eq!(sas(&hub.public_key, &phone.public_key, &secret), s(at(&v, &["pairing", "sas"])));
    assert_eq!(pairing_id(&hub.public_key, &phone.public_key, &secret), s(at(&v, &["pairing", "pairing_id"])));
    assert_eq!(relay_id(&hub.public_key, &phone.public_key, &secret), s(at(&v, &["pairing", "relay_id"])));
    assert_eq!(request_hash(&b64(at(&v, &["pairing", "request", "sealed"]))), s(at(&v, &["pairing", "request", "request_hash"])));
    assert_eq!(s(at(&v, &["pairing", "request", "rv"])), s(at(&v, &["pairing", "rendezvous"])));
}

#[test]
fn session_keys() {
    let v = vectors();
    let (hub_side, phone_side) = (hub_keys(&v), phone_keys(&v));
    let session = |k: &str| s(at(&v, &["pairing", "session", k])).to_owned();
    assert_eq!(sodium::base64url(&hub_side.tx), session("hub_tx"));
    assert_eq!(sodium::base64url(&hub_side.rx), session("hub_rx"));
    assert_eq!(sodium::base64url(&phone_side.tx), session("phone_tx"));
    assert_eq!(sodium::base64url(&phone_side.rx), session("phone_rx"));
    assert_eq!(hub_side.pairing, s(at(&v, &["pairing", "pairing_id"])));
    assert_eq!(phone_side.pairing, hub_side.pairing);
    let hub = pair(&v, "hub");
    let (_, tx) = sodium::kx_session_keys(true, &hub.public_key, &hub.secret_key, &pair(&v, "phone").public_key).unwrap();
    assert_eq!(sodium::base64url(&tx), session("kx_hub_tx"));
}

#[test]
fn earlier_pairing_of_the_same_keys() {
    let v = vectors();
    let earlier = b64(at(&v, &["pairing", "earlier_pairing", "secret"]));
    let keys = hub_session_keys(&pair(&v, "hub"), &pair(&v, "phone").public_key, &earlier).unwrap();
    assert_eq!(keys.pairing, s(at(&v, &["pairing", "earlier_pairing", "pairing_id"])));
    assert_eq!(sodium::base64url(&keys.tx), s(at(&v, &["pairing", "earlier_pairing", "hub_tx"])));
}

#[test]
fn low_order_keys_are_refused() {
    let v = vectors();
    let zero = [0u8; 32];
    let mut one = zero;
    one[0] = 1;
    for key in [zero, one] {
        assert_eq!(hub_session_keys(&pair(&v, "hub"), &key, &secret(&v)), Err(Refusal::Key));
    }
    assert!(sodium::scalar_mult(&pair(&v, "hub").secret_key, &zero).is_none());
}

// pair.request

#[test]
fn open_a_pair_request() {
    let v = vectors();
    let sealed = s(at(&v, &["pairing", "request", "sealed"]));
    let request = open_pair_request(sealed, &pair(&v, "hub"), &secret(&v), expires(&v), 1_764_420_100).unwrap();
    let expected = at(&v, &["pairing", "request", "opens_to"]);
    assert_eq!(request.phone_key, b64(&expected["phone_key"]));
    assert_eq!(request.device, s(&expected["device"]));
    assert_eq!(request.name, s(&expected["name"]));
    assert_eq!(request.platform.as_str(), s(&expected["platform"]));
    assert_eq!(request.model, s(&expected["model"]));
    assert_eq!(request.app, s(&expected["app"]));
    assert_eq!(request.at, int(&expected["at"]));
    assert_eq!(request.hash, s(at(&v, &["pairing", "request", "request_hash"])));
    let other = pair(&v, "other_hub");
    assert_eq!(open_pair_request(sealed, &other, &secret(&v), expires(&v), 1_764_420_100), Err(Refusal::Open));
}

#[test]
fn refused_requests() {
    let v = vectors();
    for item in cases(&v, &["pairing", "refuse_requests"], 9) {
        let result = open_pair_request(s(&item["sealed"]), &pair(&v, "hub"), &secret(&v), expires(&v), int(&item["now"]));
        assert_eq!(code_of(result), s(&item["code"]), "{}", s(&item["why"]));
    }
    let too_big = sodium::base64url(&[7u8; 4097]);
    assert_eq!(open_pair_request(&too_big, &pair(&v, "hub"), &secret(&v), expires(&v), 1), Err(Refusal::Size));
    assert_eq!(open_pair_request("not base64!", &pair(&v, "hub"), &secret(&v), expires(&v), 1), Err(Refusal::Shape));
}

#[test]
fn a_computers_request_opens() {
    let v = vectors();
    let request_case = at(&v, &["pairing", "computer", "request"]);
    let opens = &request_case["opens_to"];
    let request = open_pair_request(s(&request_case["sealed"]), &pair(&v, "hub"), &secret(&v), expires(&v), int(&opens["at"])).unwrap();
    assert_eq!(request.platform, Platform::Macos);
    assert_eq!(request.computer.as_deref(), Some(s(&opens["computer"])));
    assert_eq!(request.reverse, Some(true));
    assert_eq!(sas(&pair(&v, "hub").public_key, &request.phone_key, &secret(&v)), s(&request_case["sas"]));
    assert!(is_computer_id("c0ffee00-0000-4000-8000-000000000002"));
    assert!(!is_computer_id("C0FFEE00-0000-4000-8000-00000000000"));
    assert!(!is_computer_id("C0FFEE00-0000-4000-8000-00000000000G"));
}

#[test]
fn a_request_sealed_here_opens() {
    let v = vectors();
    let hub = pair(&v, "hub");
    let phone = pair(&v, "phone");
    let text = format!(
        r#"{{"v":1,"t":"pair.request","device":"fedcba9876543210","name":"Xiaomi 11T","platform":"android","model":"21081111RG","app":"1.0.0","at":5,"phone_key":"{}","proof":"{}"}}"#,
        sodium::base64url(&phone.public_key),
        sodium::base64url(&proof(&secret(&v), &phone.public_key))
    );
    let sealed = sodium::seal(text.as_bytes(), &hub.public_key).unwrap();
    let request = open_pair_request(&sodium::base64url(&sealed), &hub, &secret(&v), expires(&v), 5).unwrap();
    assert_eq!((request.platform, request.name.as_str()), (Platform::Android, "Xiaomi 11T"));
}

#[test]
fn one_request_per_code() {
    let v = vectors();
    let mut code = OpenCode::new(pair(&v, "hub"), secret(&v), expires(&v));
    for step in cases(&v, &["pairing", "conflict", "steps"], 4) {
        assert_eq!(code_of(code.offer(s(&step["sealed"]), int(&step["now"]))), s(&step["expect"]), "{}", s(&step["note"]));
    }
    assert!(code.dead());
}

#[test]
fn pair_accept_names_the_request() {
    let v = vectors();
    for item in cases(&v, &["pairing", "accept_check"], 2) {
        let matches = request_hash(&b64(&item["sent"])) == s(&item["request"]);
        assert_eq!(if matches { "ok" } else { "proof" }, s(&item["expect"]), "{}", s(&item["why"]));
    }
}

#[test]
fn pair_accept_is_written_as_the_vectors_write_it() {
    let v = vectors();
    let frame = &cases(&v, &["frames"], 5)[0];
    let written = pair_accept(
        &PairAcceptBody {
            hub: "0123456789abcdef",
            hub_name: "Mac mini Олега (дом)",
            computer: "C0FFEE00-0000-4000-8000-000000000001",
            relay: "https://aihubbar-relay.example.workers.dev",
            request: s(at(&v, &["pairing", "request", "request_hash"])),
        },
        Some("11111111111111111111111111111111"),
        1_764_420_110,
    );
    assert_eq!(String::from_utf8(written).unwrap(), s(&frame["plaintext"]));
}

// Padding and frames

#[test]
fn padding() {
    let v = vectors();
    let buckets: Vec<i64> = at(&v, &["padding", "buckets"]).as_array().unwrap().iter().map(int).collect();
    assert_eq!(buckets, BUCKETS.iter().map(|b| *b as i64).collect::<Vec<_>>());
    for item in cases(&v, &["padding", "cases"], 5) {
        let message = vec![0x61u8; int(&item[0]) as usize];
        let padded = pad(&message).unwrap();
        assert_eq!(padded.len() as i64, int(&item[1]), "{}", int(&item[0]));
        assert_eq!(unpad(&padded).unwrap(), message);
    }
    assert_eq!(pad(&vec![0x61u8; 65_520]), Err(Refusal::Size));
    assert_eq!(unpad(&[0u8; 256]), Err(Refusal::Shape));
    let mut short = vec![0x80u8];
    short.extend([0u8; 254]);
    assert_eq!(unpad(&short), Err(Refusal::Shape));
}

#[test]
fn frames_byte_for_byte() {
    let v = vectors();
    let (hub_side, phone_side) = (hub_keys(&v), phone_keys(&v));
    for item in cases(&v, &["frames"], 5) {
        let from_hub = s(&item["from"]) == "hub";
        let (sender, receiver) = if from_hub { (&hub_side, &phone_side) } else { (&phone_side, &hub_side) };
        let counter = int(&item["q"]);
        let plaintext = s(&item["plaintext"]).as_bytes();
        assert_eq!(hex(&additional_data(&sender.pairing, sender.sends, counter)), s(&item["ad"]));
        assert_eq!(pad(plaintext).unwrap().len() as i64, int(&item["padded_bytes"]));
        let frame = seal_frame(sender, counter, plaintext, Some(&b64(&item["nonce"]))).unwrap();
        let expected = &item["frame"];
        assert_eq!(frame.p, s(&expected["p"]));
        assert_eq!(frame.d as i64, int(&expected["d"]));
        assert_eq!(frame.q, int(&expected["q"]));
        assert_eq!(frame.n, s(&expected["n"]));
        assert_eq!(frame.c, s(&expected["c"]), "frame {counter} from {}", s(&item["from"]));
        let parsed = parse_frame(frame.json().as_bytes()).unwrap();
        assert_eq!(parsed, frame);
        assert_eq!(open_frame(receiver, &parsed).unwrap(), plaintext);
    }
}

#[test]
fn counter_past_the_limit_is_not_sealed() {
    let v = vectors();
    assert_eq!(seal_frame(&hub_keys(&v), MAX_SAFE_INTEGER + 1, &[], None), Err(Refusal::Shape));
}

#[test]
fn refused_frames() {
    let v = vectors();
    let (hub_side, phone_side) = (hub_keys(&v), phone_keys(&v));
    for item in cases(&v, &["refuse_frames"], 15) {
        let keys = if s(&item["to"]) == "hub" { hub_side.clone() } else { phone_side.clone() };
        let mut receiver = FrameReceiver::new(keys, ReplayWindow::default(), |_: &ReplayWindow| Ok(()));
        let code = match receiver.receive(s(&item["json"]).as_bytes()) {
            Ok(_) => "ok",
            Err(Failure::Refused(refusal)) => refusal.code(),
            Err(Failure::Store(error)) => panic!("not a refusal: {error}"),
        };
        assert_eq!(code, s(&item["code"]), "{}", s(&item["why"]));
        assert_eq!(receiver.window(), &ReplayWindow::default(), "{}: window changed", s(&item["why"]));
    }
}

#[test]
fn receive_step_by_step() {
    let v = vectors();
    let keys = if s(at(&v, &["receive", "to"])) == "hub" { hub_keys(&v) } else { phone_keys(&v) };
    let persisted = std::cell::RefCell::new(Vec::<ReplayWindow>::new());
    let mut receiver = FrameReceiver::new(keys, ReplayWindow::default(), |window: &ReplayWindow| {
        persisted.borrow_mut().push(window.clone());
        Ok(())
    });
    for (index, step) in cases(&v, &["receive", "steps"], 7).iter().enumerate() {
        let (before, writes) = (receiver.window().clone(), persisted.borrow().len());
        let result = receiver.receive(s(&step["json"]).as_bytes());
        let code = match &result {
            Ok(_) => "ok",
            Err(Failure::Refused(refusal)) => refusal.code(),
            Err(Failure::Store(error)) => panic!("{error}"),
        };
        assert_eq!(code, s(&step["expect"]), "step {index}");
        if result.is_ok() {
            assert_eq!(persisted.borrow().len(), writes + 1, "step {index}: not persisted");
            assert_eq!(persisted.borrow().last(), Some(receiver.window()));
        } else {
            assert_eq!(receiver.window(), &before, "step {index}: window changed");
            assert_eq!(persisted.borrow().len(), writes);
        }
    }
}

/// A window that could not be written hands nothing on and stays as it was.
#[test]
fn nothing_is_handed_on_when_the_window_is_not_written() {
    let v = vectors();
    let first = s(&cases(&v, &["receive", "steps"], 7)[0]["json"]).to_owned();
    let mut receiver = FrameReceiver::new(phone_keys(&v), ReplayWindow::default(), |_: &ReplayWindow| Err("disk full".to_owned()));
    assert_eq!(receiver.receive(first.as_bytes()), Err(Failure::Store("disk full".into())));
    assert_eq!(receiver.window(), &ReplayWindow::default());
}

#[test]
fn replay_window() {
    let v = vectors();
    assert_eq!(int(at(&v, &["replay", "window"])), ReplayWindow::SIZE);
    let mut window = ReplayWindow::default();
    for (index, step) in cases(&v, &["replay", "steps"], 17).iter().enumerate() {
        let counter = int(&step[0]);
        assert_eq!(window.accept(counter).is_ok(), step[1].as_bool().unwrap(), "step {index}: q = {counter}");
    }
}

#[test]
fn replay_window_edges() {
    let mut window = ReplayWindow::default();
    window.accept(MAX_SAFE_INTEGER).unwrap();
    assert!(!window.fresh(MAX_SAFE_INTEGER));
    assert!(window.fresh(MAX_SAFE_INTEGER - 255));
    assert!(!window.fresh(MAX_SAFE_INTEGER - 256));
    let mut spread = ReplayWindow::default();
    for counter in 0..=255 {
        spread.accept(counter).unwrap();
    }
    assert!(!spread.fresh(0) && !spread.fresh(63) && !spread.fresh(64) && !spread.fresh(200));
    spread.accept(300).unwrap();
    assert!(spread.fresh(299) && !spread.fresh(255) && !spread.fresh(44));
}

// The pairing on disk

fn vector_record(v: &Value) -> PairingRecord {
    let keys = hub_keys(v);
    PairingRecord {
        pairing: keys.pairing.clone(),
        phone: Phone { device: "fedcba9876543210".into(), name: "iPhone Олега".into(), platform: "ios".into(), model: "iPhone18,2".into(), app: "1.0.0".into() },
        phone_key: sodium::base64url(&pair(v, "phone").public_key),
        tx: sodium::base64url(&keys.tx),
        rx: sodium::base64url(&keys.rx),
        paired: 1_764_420_110,
        next: 0,
        window: ReplayWindow::default(),
        relay: None,
        push: None,
    }
}

fn temporary_folder(name: &str) -> std::path::PathBuf {
    std::env::temp_dir().join(format!("claudepult-{name}-{}", sodium::base64url(&sodium::random(6))))
}

#[test]
fn pairing_store_keeps_the_record() {
    let v = vectors();
    let folder = temporary_folder("mobile-store");
    let store = PairingStore::new(folder.clone(), "PC-A".into());
    assert!(store.load_all().records.is_empty() && store.is_empty());
    let mut record = vector_record(&v);
    for counter in [0, 1, 5, 63, 64, 200, 255] {
        record.window.accept(counter).unwrap();
    }
    record.next = 9_007_199_254_740_990;
    store.save(&record).unwrap();
    assert_eq!(store.load_all().records, vec![record.clone()]);
    let mut bad = record.clone();
    bad.pairing = "../x".into();
    assert!(store.save(&bad).is_err());

    // A copy on another computer is lost: dropped, so the phone pairs again.
    let elsewhere = PairingStore::new(folder.clone(), "PC-B".into());
    let read = elsewhere.load_all();
    assert!(read.records.is_empty());
    assert_eq!(read.lost, vec![record.pairing.clone()]);
    assert!(store.load_all().records.is_empty());
    let _ = std::fs::remove_dir_all(folder);
}

/// On Windows the session keys are not on the disk in the clear; a plain file of an earlier version is read and sealed.
#[cfg(windows)]
#[test]
fn pairing_files_are_sealed_on_windows() {
    let v = vectors();
    let folder = temporary_folder("mobile-sealed");
    let store = PairingStore::new(folder.clone(), "PC-A".into());
    let record = vector_record(&v);
    let path = folder.join(format!("{}.json", record.pairing));
    store.save(&record).unwrap();
    let bytes = std::fs::read(&path).unwrap();
    assert!(bytes.starts_with(b"AIHB-DPAPI1\n"));
    let needle = record.tx.as_bytes();
    assert!(!bytes.windows(needle.len()).any(|w| w == needle), "the key is not in the file");
    assert_eq!(store.load_all().records, vec![record.clone()]);

    // An earlier version's plain file.
    let plain = serde_json::json!({"machine": "PC-A", "record": record});
    std::fs::write(&path, serde_json::to_vec(&plain).unwrap()).unwrap();
    assert_eq!(store.load_all().records, vec![record.clone()]);
    assert!(std::fs::read(&path).unwrap().starts_with(b"AIHB-DPAPI1\n"), "sealed on reading");
    assert_eq!(store.load_all().records, vec![record.clone()]);

    // A sealed file that doesn't open (another account's, changed) is lost.
    let mut changed = std::fs::read(&path).unwrap();
    let last = changed.len() - 1;
    changed[last] ^= 1;
    std::fs::write(&path, changed).unwrap();
    assert_eq!(store.load_all().lost, vec![record.pairing.clone()]);
    let _ = std::fs::remove_dir_all(folder);
}

#[test]
fn a_window_from_disk_is_checked() {
    assert!(serde_json::from_str::<ReplayWindow>(r#"{"highest":-1,"seen":[1,0,0,0]}"#).is_err());
    assert!(serde_json::from_str::<ReplayWindow>(r#"{"highest":3,"seen":[1,0,0]}"#).is_err());
    assert!(serde_json::from_str::<ReplayWindow>(r#"{"highest":-2,"seen":[0,0,0,0]}"#).is_err());
    let window: ReplayWindow = serde_json::from_str(r#"{"highest":3,"seen":[9,0,0,0]}"#).unwrap();
    assert!(!window.fresh(3) && window.fresh(2) && !window.fresh(0));
}

#[test]
fn session_writes_the_window_before_handing_on() {
    let v = vectors();
    let folder = temporary_folder("mobile-session");
    let store = PairingStore::new(folder.clone(), "PC-A".into());
    let from_phone = cases(&v, &["frames"], 5)
        .iter()
        .find(|f| s(&f["from"]) == "phone" && int(&f["q"]) == 7)
        .expect("the phone's frame 7");
    let json = &from_phone["frame"];
    let text = Out::object(vec![
        ("p", Out::str(s(&json["p"]))),
        ("d", Out::Integer(1)),
        ("q", Out::Integer(7)),
        ("n", Out::str(s(&json["n"]))),
        ("c", Out::str(s(&json["c"]))),
    ])
    .text();
    let mut session = PairingSession::new(vector_record(&v), Some(store.clone())).unwrap();
    let Envelope::Known(message) = session.open(text.as_bytes()).unwrap() else { panic!("not opened") };
    assert_eq!(message.t, MessageType::ApprovalAnswer);
    let saved = store.load_all().records.remove(0);
    assert_eq!(&saved.window, &session.record().window);
    assert_eq!(saved.window.highest(), 7);
    assert_eq!(session.open(text.as_bytes()).err(), Some(Failure::Refused(Refusal::Replay)));

    // Sealing: the next counter is on disk before the frame exists.
    let frame = session.seal(b"{}").unwrap();
    assert!(frame.contains(r#""q":0"#));
    assert_eq!(store.load_all().records[0].next, 1);
    let _ = std::fs::remove_dir_all(folder);
}

// Messages

#[test]
fn valid_messages() {
    let v = vectors();
    for item in cases(&v, &["messages", "valid"], 84) {
        let bytes = serde_json::to_vec(item).unwrap();
        let Envelope::Known(message) = parse_message(&bytes).unwrap() else { panic!("{} read as unknown", s(&item["t"])) };
        assert_eq!(message.t.as_str(), s(&item["t"]));
        assert_eq!(message.id, s(&item["id"]));
        assert_eq!(Some(&message.b), item["b"].as_object());
        let command = hub_command(&message).unwrap_or_else(|e| panic!("{}: {e}", s(&item["t"])));
        assert_eq!(!matches!(command, HubCommand::NotForHub(_)), message.t.phone_sends(), "{}", message.t.as_str());
    }
}

#[test]
fn invalid_messages() {
    let v = vectors();
    let mut checked_bodies = 0;
    for item in cases(&v, &["messages", "invalid"], 51) {
        let why = s(&item["why"]);
        let bytes = serde_json::to_vec(&item["message"]).unwrap();
        if item["envelope"].as_bool() == Some(true) {
            assert_eq!(code_of(parse_message(&bytes)), s(&item["code"]), "{why}");
            continue;
        }
        let Envelope::Known(message) = parse_message(&bytes).unwrap() else { panic!("{why}: envelope refused") };
        // Bodies of what only the hub sends are the phone's to check; the hub checks what it receives.
        if !message.t.phone_sends() {
            continue;
        }
        checked_bodies += 1;
        assert_eq!(code_of(hub_command(&message)), s(&item["code"]), "{why}");
    }
    assert_eq!(checked_bodies, 34);
}

#[test]
fn unknown_type_is_answered_unknown() {
    let v = vectors();
    let unknown = at(&v, &["messages", "unknown"]);
    let id = s(&unknown["id"]).to_owned();
    assert_eq!(parse_message(&serde_json::to_vec(unknown).unwrap()).unwrap(), Envelope::Unknown { t: "future.thing".into(), id: id.clone() });
    let reply = unknown_reply(&id, Some("99999999999999999999999999999999"), 1_764_420_001);
    assert_eq!(
        String::from_utf8(reply.clone()).unwrap(),
        format!(r#"{{"v":1,"t":"reply","id":"99999999999999999999999999999999","re":"{id}","at":1764420001,"b":{{"ok":false,"error":{{"code":"unknown"}}}}}}"#)
    );
    let Envelope::Known(parsed) = parse_message(&reply).unwrap() else { panic!("reply not read back") };
    assert_eq!((parsed.t, parsed.re.as_deref()), (MessageType::Reply, Some(id.as_str())));
}

#[test]
fn command_time() {
    let v = vectors();
    for item in cases(&v, &["command_time"], 8) {
        let t = MessageType::parse(s(&item["t"])).unwrap();
        let message = Message { t, id: "0".repeat(32), re: None, at: int(&item["at"]), b: Default::default() };
        assert_eq!(check_command_time(&message, int(&item["now"])).is_ok(), item["ok"].as_bool().unwrap(), "{} at {}", t.as_str(), message.at);
    }
}

#[test]
fn seals_the_bytes_as_given() {
    let v = vectors();
    // Spacing and key order a JSON encoder would change: the frame opens to exactly these bytes.
    let text = r#"{ "v":1, "b":{}, "t":"sync", "id":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "re":null, "at":5 }"#;
    let frame = seal_frame(&phone_keys(&v), 3, text.as_bytes(), None).unwrap();
    assert_eq!(open_frame(&hub_keys(&v), &frame).unwrap(), text.as_bytes());
}

#[test]
fn texts_are_written_as_javascript_writes_them() {
    let out = Out::object(vec![("a", Out::str("кавычка \" слэш \\ \n\t\u{1}")), ("n", Out::Number(3.0)), ("x", Out::Number(0.5))]);
    assert_eq!(out.text(), "{\"a\":\"кавычка \\\" слэш \\\\ \\n\\t\\u0001\",\"n\":3,\"x\":0.5}");
}

/// This computer's id holds a pairing to it: there must be one on every system the app runs on.
#[test]
fn this_computer_has_an_id() {
    let id = super::store::machine_id().expect("a machine id");
    assert!(id.len() >= 8, "{id}");
    assert_eq!(super::store::machine_id(), Some(id));
}

/// The two pushes of the vectors, sealed byte for byte; the label is a push's own, never a frame's.
#[test]
fn pushes_byte_for_byte() {
    use super::push::{push_additional_data, seal_push, PUSH_MAX_MESSAGE_BYTES};
    let v = vectors();
    let keys = hub_keys(&v);
    for case in cases(&v, &["push", "pushes"], 2) {
        let plaintext = s(&case["plaintext"]).as_bytes();
        assert!(plaintext.len() <= PUSH_MAX_MESSAGE_BYTES);
        assert_eq!(hex(&push_additional_data(&keys.pairing)), s(&case["ad_hex"]));
        let sealed = seal_push(&keys, plaintext, Some(&b64(&case["nonce"]))).unwrap();
        assert_eq!((sealed.p.as_str(), sealed.n.as_str(), sealed.c.as_str()), (s(at(case, &["sealed", "p"])), s(at(case, &["sealed", "n"])), s(at(case, &["sealed", "c"]))));
        assert_eq!(b64(at(case, &["sealed", "c"])).len(), int(&case["padded_bytes"]) as usize + sodium::TAG_BYTES);
        // The phone opens it with its receiving key and the same label.
        let padded = sodium::aead_decrypt(&b64(at(case, &["sealed", "c"])), &push_additional_data(&sealed.p), &b64(&case["nonce"]), &phone_keys(&v).rx).unwrap();
        assert_eq!(sodium::unpad(&padded, padded.len()).unwrap(), plaintext);
        assert!(matches!(parse_message(plaintext), Ok(Envelope::Known(Message { t: MessageType::Push, .. }))));
    }
    // A push's sealed part never opens as a frame's, nor with the sending key of the other side.
    assert_eq!(seal_push(&phone_keys(&v), b"{}", None), Err(Refusal::Direction));
}
