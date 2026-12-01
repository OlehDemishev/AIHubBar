//! Frames (protocol README «Frames»): padding, sealing, opening and the replay window (the Mac's `MobileFrame.swift`).

use serde::{Deserialize, Serialize};
use super::encoding::{is_lower_hex, parse_json, safe_integer, u64be, unhex, Out};
use super::pairing::{Direction, SessionKeys};
use super::sodium;
use super::{Failure, Refusal, MAX_SAFE_INTEGER};

/// Padded plaintext sizes; a message is padded to the smallest that is bigger than it.
pub const BUCKETS: [usize; 5] = [256, 1024, 4096, 16_384, 65_520];
pub const MAX_MESSAGE_BYTES: usize = 65_519;
pub const MAX_CIPHERTEXT: usize = 65_536;
pub const MAX_FRAME_JSON: usize = 96 * 1024;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frame {
    pub p: String,
    pub d: Direction,
    pub q: i64,
    pub n: String,
    pub c: String,
}

impl Frame {
    /// The frame on the wire, fields in the protocol's order.
    pub fn json(&self) -> String {
        Out::object(vec![
            ("p", Out::str(&self.p)),
            ("d", Out::Integer(self.d as i64)),
            ("q", Out::Integer(self.q)),
            ("n", Out::str(&self.n)),
            ("c", Out::str(&self.c)),
        ])
        .text()
    }
}

pub fn additional_data(pairing: &str, direction: Direction, counter: i64) -> Vec<u8> {
    let mut out = b"aihb1".to_vec();
    out.extend(unhex(pairing).unwrap_or_default());
    out.push(direction as u8);
    out.extend(u64be(counter));
    out
}

/// ISO/IEC 7816-4 padding to the bucket the message fits; `size` over 65 519 bytes.
pub fn pad(message: &[u8]) -> Result<Vec<u8>, Refusal> {
    let bucket = BUCKETS.iter().find(|&&b| message.len() < b).ok_or(Refusal::Size)?;
    sodium::pad(message, *bucket).ok_or(Refusal::Size)
}

pub fn unpad(padded: &[u8]) -> Result<Vec<u8>, Refusal> {
    if !BUCKETS.contains(&padded.len()) {
        return Err(Refusal::Shape);
    }
    sodium::unpad(padded, padded.len()).ok_or(Refusal::Shape)
}

/// Seals one message — its bytes exactly as given, never re-encoded — as frame `counter` of this side's direction.
/// The caller keeps the next counter on disk before sending. `nonce` only for the vectors.
pub fn seal_frame(keys: &SessionKeys, counter: i64, message: &[u8], nonce: Option<&[u8]>) -> Result<Frame, Refusal> {
    if !(0..=MAX_SAFE_INTEGER).contains(&counter) {
        return Err(Refusal::Shape);
    }
    let n = nonce.map(<[u8]>::to_vec).unwrap_or_else(|| sodium::random(sodium::NONCE_BYTES));
    if n.len() != sodium::NONCE_BYTES {
        return Err(Refusal::Shape);
    }
    let c = sodium::aead_encrypt(&pad(message)?, &additional_data(&keys.pairing, keys.sends, counter), &n, &keys.tx);
    Ok(Frame { p: keys.pairing.clone(), d: keys.sends, q: counter, n: sodium::base64url(&n), c: sodium::base64url(&c) })
}

/// A frame's shape from its JSON text, not opened: `size`, `shape`.
pub fn parse_frame(json: &[u8]) -> Result<Frame, Refusal> {
    if json.len() > MAX_FRAME_JSON {
        return Err(Refusal::Size);
    }
    let value = parse_json(json)?;
    let object = value.as_object().ok_or(Refusal::Shape)?;
    let mut keys: Vec<&str> = object.keys().map(String::as_str).collect();
    keys.sort_unstable();
    if keys != ["c", "d", "n", "p", "q"] {
        return Err(Refusal::Shape);
    }
    let p = object["p"].as_str().filter(|p| is_lower_hex(p, 32)).ok_or(Refusal::Shape)?;
    let d = match safe_integer(&object["d"]) {
        Some(0) => Direction::HubToPhone,
        Some(1) => Direction::PhoneToHub,
        _ => return Err(Refusal::Shape),
    };
    let q = safe_integer(&object["q"]).filter(|q| *q >= 0).ok_or(Refusal::Shape)?;
    let n = object["n"].as_str().ok_or(Refusal::Shape)?;
    let c = object["c"].as_str().ok_or(Refusal::Shape)?;
    Ok(Frame { p: p.to_owned(), d, q, n: n.to_owned(), c: c.to_owned() })
}

/// Opens a frame the other side sent: `pairing`, `direction`, `shape`, `size`, `open`. Replay is `FrameReceiver`'s,
/// which is what a side should use. Returns the message's UTF-8 bytes.
pub fn open_frame(keys: &SessionKeys, frame: &Frame) -> Result<Vec<u8>, Refusal> {
    if frame.p != keys.pairing {
        return Err(Refusal::Pairing);
    }
    if frame.d == keys.sends {
        return Err(Refusal::Direction);
    }
    let n = sodium::from_base64url(&frame.n).ok_or(Refusal::Shape)?;
    let c = sodium::from_base64url(&frame.c).ok_or(Refusal::Shape)?;
    if n.len() != sodium::NONCE_BYTES {
        return Err(Refusal::Shape);
    }
    if c.len() > MAX_CIPHERTEXT {
        return Err(Refusal::Size);
    }
    let opened = sodium::aead_decrypt(&c, &additional_data(&frame.p, frame.d, frame.q), &n, &keys.rx).ok_or(Refusal::Open)?;
    let message = unpad(&opened)?;
    if std::str::from_utf8(&message).is_err() {
        return Err(Refusal::Shape);
    }
    Ok(message)
}

/// Which counters of one direction were accepted: the highest, and which of the 255 below it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct ReplayWindow {
    highest: i64,
    /// Bit `i` (word `i / 64`, bit `i % 64`): counter `highest - i` accepted.
    seen: [u64; 4],
}

impl Default for ReplayWindow {
    fn default() -> Self {
        ReplayWindow { highest: -1, seen: [0; 4] }
    }
}

impl ReplayWindow {
    pub const SIZE: i64 = 256;

    pub fn highest(&self) -> i64 {
        self.highest
    }

    /// Whether `counter` would be accepted now.
    pub fn fresh(&self, counter: i64) -> bool {
        if counter > self.highest {
            return true;
        }
        let back = self.highest - counter;
        back < Self::SIZE && !self.bit(back as usize)
    }

    /// Records a counter whose frame opened.
    pub fn accept(&mut self, counter: i64) -> Result<(), Refusal> {
        if !self.fresh(counter) {
            return Err(Refusal::Replay);
        }
        if counter > self.highest {
            let shift = if self.highest < 0 { Self::SIZE } else { counter - self.highest };
            self.seen = if shift >= Self::SIZE { [1, 0, 0, 0] } else { shifted(self.seen, shift as usize) };
            self.seen[0] |= 1;
            self.highest = counter;
        } else {
            let back = (self.highest - counter) as usize;
            self.seen[back / 64] |= 1 << (back % 64);
        }
        Ok(())
    }

    fn bit(&self, index: usize) -> bool {
        self.seen[index / 64] >> (index % 64) & 1 == 1
    }
}

/// Moves every bit `count` places up (older); what passes 255 falls off.
fn shifted(words: [u64; 4], count: usize) -> [u64; 4] {
    let (whole, bits) = (count / 64, count % 64);
    let mut out = [0u64; 4];
    for (index, slot) in out.iter_mut().enumerate() {
        let Some(source) = index.checked_sub(whole) else { continue };
        let mut value = words[source] << bits;
        if bits > 0 && source > 0 {
            value |= words[source - 1] >> (64 - bits);
        }
        *slot = value;
    }
    out
}

// A window read from disk is checked like anything else that comes in.
impl<'de> Deserialize<'de> for ReplayWindow {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        #[derive(Deserialize)]
        struct Raw {
            highest: i64,
            seen: Vec<u64>,
        }
        let raw = Raw::deserialize(deserializer)?;
        let seen: [u64; 4] = raw.seen.try_into().map_err(|_| serde::de::Error::custom("bad replay window"))?;
        if !(-1..=MAX_SAFE_INTEGER).contains(&raw.highest) || (raw.highest < 0 && seen != [0; 4]) {
            return Err(serde::de::Error::custom("bad replay window"));
        }
        Ok(ReplayWindow { highest: raw.highest, seen })
    }
}

/// One side's receiving end of a pairing: parse, refuse a replay, open, then record the counter and **write the
/// window to disk before the message is handed on**. A frame that fails in any way, or a window that could not be
/// written, leaves the window as it was and hands nothing on.
pub struct FrameReceiver<F: FnMut(&ReplayWindow) -> Result<(), String>> {
    pub keys: SessionKeys,
    window: ReplayWindow,
    persist: F,
}

impl<F: FnMut(&ReplayWindow) -> Result<(), String>> FrameReceiver<F> {
    pub fn new(keys: SessionKeys, window: ReplayWindow, persist: F) -> Self {
        FrameReceiver { keys, window, persist }
    }

    pub fn window(&self) -> &ReplayWindow {
        &self.window
    }

    /// The opened message's UTF-8 bytes.
    pub fn receive(&mut self, json: &[u8]) -> Result<Vec<u8>, Failure> {
        let frame = parse_frame(json)?;
        if frame.p != self.keys.pairing {
            return Err(Refusal::Pairing.into());
        }
        if frame.d == self.keys.sends {
            return Err(Refusal::Direction.into());
        }
        if !self.window.fresh(frame.q) {
            return Err(Refusal::Replay.into());
        }
        let message = open_frame(&self.keys, &frame)?;
        let mut next = self.window.clone();
        next.accept(frame.q)?;
        (self.persist)(&next).map_err(Failure::Store)?;
        self.window = next;
        Ok(message)
    }
}

