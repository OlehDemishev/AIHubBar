//! The hub's side of the AI Hub Bar mobile protocol, version 1, for Windows and Linux (docs/specs/SPEC-1.0.md «The
//! computers»: the same side as the Mac's `AIHubBar/Mobile/`, in Rust). The wire is defined in the private repository
//! AIHubBar-mobile; `AIHubBarTests/Fixtures/mobile-protocol-v1.json` is its test vectors, shared with the Mac's tests,
//! and `tests` runs every case. `hub` is the hub's logic, `lan` its server on the local network, `relay` its side of the relay for
//! every other network and `push` what it seals for a phone that is away.

pub mod encoding;
pub mod frame;
pub mod hub;
pub mod identity;
pub mod lan;
pub mod link;
pub mod link_client;
pub mod messages;
pub mod pairing;
pub mod push;
pub mod relay;
pub mod sodium;
pub mod state;
pub mod store;

#[cfg(test)]
mod hub_tests;
#[cfg(test)]
mod tests;

use std::path::PathBuf;

/// The largest integer every side reads exactly (2⁵³ − 1): counters, times.
pub const MAX_SAFE_INTEGER: i64 = 9_007_199_254_740_991;

/// Why something was refused (README «Refusals»); the vectors name the code each case must fail with.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    Shape,
    Version,
    Expired,
    Proof,
    Key,
    Conflict,
    Open,
    Pairing,
    Direction,
    Replay,
    Size,
}

impl Refusal {
    pub fn code(self) -> &'static str {
        match self {
            Refusal::Shape => "shape",
            Refusal::Version => "version",
            Refusal::Expired => "expired",
            Refusal::Proof => "proof",
            Refusal::Key => "key",
            Refusal::Conflict => "conflict",
            Refusal::Open => "open",
            Refusal::Pairing => "pairing",
            Refusal::Direction => "direction",
            Refusal::Replay => "replay",
            Refusal::Size => "size",
        }
    }
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(self.code())
    }
}

impl std::error::Error for Refusal {}

/// A frame refused, or the disk not written: either way nothing is handed on.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failure {
    Refused(Refusal),
    Store(String),
}

impl From<Refusal> for Failure {
    fn from(refusal: Refusal) -> Self {
        Failure::Refused(refusal)
    }
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Failure::Refused(refusal) => write!(f, "refused: {refusal}"),
            Failure::Store(error) => write!(f, "not written: {error}"),
        }
    }
}

/// `…\ClaudePult\Mobile` (a debug build `Mobile-debug`, so trying it never touches the installed app's phones).
pub fn folder() -> PathBuf {
    crate::paths::data_dir().join(if cfg!(debug_assertions) { "Mobile-debug" } else { "Mobile" })
}
