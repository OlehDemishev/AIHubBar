//! Computers in this network that take SSH (the Mac's `SSHDiscovery`, `SSHConfigHosts` and `NewComputerHint.unknown`):
//! a Mac with «Удалённый вход» on announces itself as `_ssh._tcp`, and so do Linux machines with Avahi. On Windows
//! the look goes through the system's own mDNS (`DnsServiceBrowse`, Windows 10 1809 and later): the DNS Client
//! service listens, not this app, so the firewall asks nothing. On Linux it is `avahi-browse`, when it is there.

use std::time::Duration;

use serde::Serialize;

use crate::remote::{is_valid_host, Machine};

#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Found {
    /// What the computer calls itself: «MacBook Air Олега».
    pub name: String,
    /// `MacBook-Air.local`, once resolved.
    pub host: Option<String>,
}

/// `MacBook-Air.local.` → `MacBook-Air.local`; None for a target `ssh` could not take as one word.
pub fn host_from_target(target: &str) -> Option<String> {
    let host = target.trim().trim_end_matches('.');
    (is_valid_host(host) && !host.contains('@')).then(|| host.to_owned())
}

/// `MacBook Air Олега._ssh._tcp.local` → `MacBook Air Олега`: the instance part, DNS-SD escapes undone
/// (`\.`, `\\`, `\032`).
pub fn instance_name(full: &str) -> Option<String> {
    let full = full.trim_end_matches('.');
    let lower = full.to_lowercase();
    let suffix = "._ssh._tcp.local";
    if !lower.ends_with(suffix) {
        return None;
    }
    let raw = &full[..full.len() - suffix.len()];
    let name = unescape(raw);
    (!name.trim().is_empty()).then_some(name)
}

/// DNS-SD's escapes: `\` before a character keeps it, `\DDD` is one byte in decimal (the name is UTF-8).
fn unescape(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'\\' && i + 1 < bytes.len() {
            let digits = &bytes[i + 1..(i + 4).min(bytes.len())];
            if digits.len() == 3 && digits.iter().all(u8::is_ascii_digit) {
                let value = digits.iter().fold(0u32, |n, d| n * 10 + u32::from(d - b'0'));
                if let Ok(byte) = u8::try_from(value) {
                    out.push(byte);
                    i += 4;
                    continue;
                }
            }
            out.push(bytes[i + 1]);
            i += 2;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Hosts named in `~/.ssh/config`: plain names of `Host` lines; patterns (`*`, `?`, `!`) are not computers.
pub fn config_hosts(text: &str) -> Vec<String> {
    let mut hosts: Vec<String> = Vec::new();
    for line in text.lines() {
        let words: Vec<&str> = line.trim().split(|c| c == ' ' || c == '\t' || c == '=').filter(|w| !w.is_empty()).collect();
        if words.first().map(|w| w.to_lowercase()) != Some("host".into()) {
            continue;
        }
        for name in &words[1..] {
            if !name.contains(['*', '?', '!']) && is_valid_host(name) && !hosts.iter().any(|h| h == name) {
                hosts.push((*name).to_owned());
            }
        }
    }
    hosts
}

/// `~/.ssh/config`'s hosts, the file Windows' OpenSSH reads too.
pub fn read_config_hosts() -> Vec<String> {
    dirs::home_dir()
        .and_then(|home| std::fs::read_to_string(home.join(".ssh").join("config")).ok())
        .map(|text| config_hosts(&text))
        .unwrap_or_default()
}

fn bare_host(host: &str) -> String {
    host.rsplit('@').next().unwrap_or(host).trim().trim_end_matches('.').to_lowercase()
}

/// The computers found that are none of the added ones: by the address they announce, or by their name.
pub fn unknown(found: &[Found], machines: &[Machine]) -> Vec<Found> {
    let hosts: Vec<String> = machines.iter().map(|m| bare_host(&m.host)).collect();
    let names: Vec<String> = machines.iter().map(|m| m.name.trim().to_lowercase()).collect();
    found
        .iter()
        .filter(|item| match &item.host {
            Some(host) => !hosts.contains(&bare_host(host)) && !names.contains(&item.name.to_lowercase()),
            None => false,
        })
        .cloned()
        .collect()
}

/// `~/.ssh/config`'s hosts that are not added yet.
pub fn unknown_config_hosts(hosts: &[String], machines: &[Machine]) -> Vec<String> {
    let added: Vec<String> = machines.iter().map(|m| bare_host(&m.host)).collect();
    hosts.iter().filter(|h| !added.contains(&bare_host(h))).cloned().collect()
}

/// This computer's own announced name, `NAME.local`, so it is never offered to itself.
fn own_host() -> Option<String> {
    std::env::var("COMPUTERNAME")
        .or_else(|_| std::env::var("HOSTNAME"))
        .ok()
        .map(|name| format!("{}.local", name.trim()).to_lowercase())
}

fn finish(mut found: Vec<Found>) -> Vec<Found> {
    let own = own_host();
    found.retain(|item| item.host.as_ref().map(|h| Some(h.to_lowercase()) != own).unwrap_or(true));
    found.sort_by_key(|item| item.name.to_lowercase());
    found.dedup_by(|a, b| a.name == b.name);
    found
}

/// One line of `avahi-browse -rpt _ssh._tcp`: `=;eth0;IPv4;MacBook\032Air;_ssh._tcp;local;MacBook-Air.local;…`.
pub fn parse_avahi(text: &str) -> Vec<Found> {
    let mut found: Vec<Found> = Vec::new();
    for line in text.lines() {
        let fields: Vec<&str> = line.split(';').collect();
        if fields.len() < 7 || fields[0] != "=" || fields[4] != "_ssh._tcp" {
            continue;
        }
        let name = unescape(fields[3]);
        let host = host_from_target(fields[6]);
        match found.iter_mut().find(|f| f.name == name) {
            Some(item) => {
                if item.host.is_none() {
                    item.host = host;
                }
            }
            None => found.push(Found { name, host }),
        }
    }
    found
}

/// Looks for `look` (the Mac's wizard looks while it is open; the hint for twenty seconds), resolving each computer
/// found to the name it announces. Err with the system's words when the look could not start.
pub fn look(look: Duration) -> Result<Vec<Found>, String> {
    let found = imp::look("_ssh._tcp.local", look)?;
    Ok(finish(found.into_iter().filter_map(|(full, host)| instance_name(&full).map(|name| Found { name, host })).collect()))
}

#[cfg(windows)]
mod imp {
    use std::collections::HashMap;
    use std::sync::{Arc, Mutex};
    use std::time::Duration;

    use windows_sys::Win32::Foundation::DNS_REQUEST_PENDING;
    use windows_sys::Win32::NetworkManagement::Dns::{
        DnsFree, DnsFreeRecordList, DnsServiceBrowse, DnsServiceBrowseCancel, DNS_QUERY_REQUEST_VERSION1, DNS_RECORDW,
        DNS_SERVICE_BROWSE_REQUEST, DNS_SERVICE_BROWSE_REQUEST_0, DNS_SERVICE_CANCEL, DNS_TYPE_PTR, DNS_TYPE_SRV,
    };

    use super::host_from_target;

    /// What the callbacks have seen: full instance names, and the host each one's SRV record names. A Mac answers
    /// the browse with its SRV record alongside (`DnsServiceResolve` never answered for a Mac in a live try,
    /// 2026-12-01). The callbacks may come after the cancel, so their context is never freed (a few bytes per look).
    #[derive(Default)]
    struct Seen {
        names: Vec<String>,
        hosts: HashMap<String, String>,
    }

    fn wide(text: &str) -> Vec<u16> {
        text.encode_utf16().chain(std::iter::once(0)).collect()
    }

    unsafe fn from_wide(pointer: *const u16) -> Option<String> {
        if pointer.is_null() {
            return None;
        }
        let mut len = 0;
        while *pointer.add(len) != 0 {
            len += 1;
        }
        Some(String::from_utf16_lossy(std::slice::from_raw_parts(pointer, len)))
    }

    unsafe extern "system" fn browsed(status: u32, context: *const core::ffi::c_void, record: *const DNS_RECORDW) {
        if status == 0 && !context.is_null() {
            let seen = &*(context as *const Mutex<Seen>);
            let mut seen = seen.lock().unwrap();
            let mut next = record;
            while !next.is_null() {
                let item = &*next;
                if item.wType == DNS_TYPE_PTR {
                    if let Some(name) = from_wide(item.Data.PTR.pNameHost) {
                        if !seen.names.contains(&name) {
                            seen.names.push(name);
                        }
                    }
                } else if item.wType == DNS_TYPE_SRV {
                    let host = from_wide(item.Data.SRV.pNameTarget).as_deref().and_then(host_from_target);
                    if let (Some(name), Some(host)) = (from_wide(item.pName), host) {
                        seen.hosts.insert(name.to_lowercase(), host);
                    }
                }
                next = item.pNext;
            }
        }
        if !record.is_null() {
            DnsFree(record as *const core::ffi::c_void, DnsFreeRecordList);
        }
    }

    /// Full instance names (`MacBook Air._ssh._tcp.local`) and the host each one's SRV record names.
    pub fn look(service: &str, duration: Duration) -> Result<Vec<(String, Option<String>)>, String> {
        let seen: Arc<Mutex<Seen>> = Arc::default();
        // Kept alive for good: Windows may call back after the cancel.
        let context = Arc::into_raw(seen.clone()) as *mut core::ffi::c_void;
        let query = Box::leak(wide(service).into_boxed_slice());
        let request = DNS_SERVICE_BROWSE_REQUEST {
            Version: DNS_QUERY_REQUEST_VERSION1,
            InterfaceIndex: 0,
            QueryName: query.as_ptr(),
            Anonymous: DNS_SERVICE_BROWSE_REQUEST_0 { pBrowseCallback: Some(browsed) },
            pQueryContext: context,
        };
        let mut cancel = DNS_SERVICE_CANCEL::default();
        let status = unsafe { DnsServiceBrowse(&request, &mut cancel) };
        if status != DNS_REQUEST_PENDING {
            return Err(std::io::Error::from_raw_os_error(status).to_string());
        }
        std::thread::sleep(duration);
        unsafe {
            DnsServiceBrowseCancel(&cancel);
        }
        let seen = seen.lock().unwrap();
        Ok(seen.names.iter().map(|full| (full.clone(), seen.hosts.get(&full.to_lowercase()).cloned())).collect())
    }
}

#[cfg(not(windows))]
mod imp {
    use std::process::{Command, Stdio};
    use std::time::Duration;

    use super::parse_avahi;

    /// `avahi-browse` dumps what it knows and ends (`-t`); a Linux without Avahi says so. Its names come back as
    /// full instance names, as on Windows.
    pub fn look(service: &str, _duration: Duration) -> Result<Vec<(String, Option<String>)>, String> {
        let kind = service.trim_end_matches(".local");
        let output = Command::new("avahi-browse")
            .args(["-rpt", kind])
            .stdin(Stdio::null())
            .output()
            .map_err(|error| format!("avahi-browse: {error}"))?;
        Ok(parse_avahi(&String::from_utf8_lossy(&output.stdout))
            .into_iter()
            .map(|found| (format!("{}.{service}", found.name.replace('\\', "\\\\").replace('.', "\\.")), found.host))
            .collect())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn machine(name: &str, host: &str) -> Machine {
        Machine { name: name.into(), host: host.into(), ..Machine::new() }
    }

    #[test]
    fn instance_names_lose_the_service_and_their_escapes() {
        assert_eq!(instance_name("MacBook Air Олега._ssh._tcp.local"), Some("MacBook Air Олега".into()));
        assert_eq!(instance_name("Mac\\.mini._SSH._tcp.local."), Some("Mac.mini".into()));
        assert_eq!(instance_name("Mac\\032mini._ssh._tcp.local"), Some("Mac mini".into()));
        assert_eq!(instance_name("printer._ipp._tcp.local"), None);
        assert_eq!(instance_name("._ssh._tcp.local"), None);
    }

    #[test]
    fn targets_become_hosts_ssh_takes() {
        assert_eq!(host_from_target("MacBook-Air.local."), Some("MacBook-Air.local".into()));
        assert_eq!(host_from_target("bad host.local"), None);
        assert_eq!(host_from_target("me@mac.local"), None);
    }

    #[test]
    fn config_hosts_are_plain_names() {
        let text = "Host mini air.local\n  User me\nHost *.corp !bad\nhost=build-box\nHostName ignored\nHost mini\n";
        assert_eq!(config_hosts(text), vec!["mini", "air.local", "build-box"]);
    }

    #[test]
    fn avahi_lines_are_resolved_computers() {
        let text = "+;eth0;IPv4;MacBook\\032Air;_ssh._tcp;local\n\
                    =;eth0;IPv4;MacBook\\032Air;_ssh._tcp;local;MacBook-Air.local;192.168.1.5;22;\n\
                    =;eth0;IPv6;MacBook\\032Air;_ssh._tcp;local;MacBook-Air.local;fe80::1;22;\n\
                    =;eth0;IPv4;nas;_sftp-ssh._tcp;local;nas.local;192.168.1.9;22;\n";
        assert_eq!(parse_avahi(text), vec![Found { name: "MacBook Air".into(), host: Some("MacBook-Air.local".into()) }]);
    }

    #[test]
    fn a_computer_in_the_network_is_new_until_it_is_added() {
        let found = vec![
            Found { name: "MacBook Air".into(), host: Some("MacBook-Air.local".into()) },
            Found { name: "Mac mini".into(), host: Some("Mac-mini.local".into()) },
            Found { name: "Studio".into(), host: Some("studio.local".into()) },
            Found { name: "Unresolved".into(), host: None },
        ];
        let machines = vec![machine("Air", "me@macbook-air.local"), machine("studio", "10.0.0.4")];
        let names: Vec<String> = unknown(&found, &machines).into_iter().map(|f| f.name).collect();
        assert_eq!(names, vec!["Mac mini"]);
        assert_eq!(unknown_config_hosts(&["mini".into(), "macbook-air.local".into()], &machines), vec!["mini"]);
    }

    /// The real look on this computer: it must start and end in time, whatever the network holds.
    #[test]
    fn the_look_ends_in_time() {
        let start = std::time::Instant::now();
        let result = look(Duration::from_secs(1));
        if cfg!(windows) {
            assert!(result.is_ok(), "{result:?}");
        }
        assert!(start.elapsed() < Duration::from_secs(60));
    }
}
