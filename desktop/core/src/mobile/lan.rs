//! The hub's WebSocket server on the local network (protocol README «Same network»; the Mac's `MobileLAN.swift`):
//! `ws://<host:port>/v1`, text messages of at most 96 KiB, announced as `_aihubbar._tcp` with `h=<hub id>`, `v=1`.
//! Every frame is sealed end to end, so plain `ws://` is enough. Any path is served, as on the Mac.
//!
//! Windows asks once whether the app may take connections on private networks, the first time the server starts —
//! which is only when a phone is being paired or is paired (`Hub::is_needed`).

use std::net::{SocketAddr, TcpListener, TcpStream, UdpSocket};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tungstenite::protocol::frame::coding::CloseCode;
use tungstenite::protocol::{CloseFrame, WebSocketConfig};
use tungstenite::{Message, WebSocket};

use super::frame::MAX_FRAME_JSON;
use super::hub::{close, Connection, Hub};
use super::pairing::is_lan_address;

/// The port the hub listens on when it is free (the Mac's too). The phone keeps the address from the QR code, so the
/// port stays the same across restarts.
pub const LAN_PORT: u16 = 47321;
pub const SERVICE_TYPE: &str = "_aihubbar._tcp";
/// Open sockets at once; more are closed straight away.
pub const MAX_CONNECTIONS: usize = 32;
/// One phone needs one socket; a few more cover a reconnect before the old one is seen closed.
pub const MAX_CONNECTIONS_PER_HOST: usize = 4;
/// A socket that says nothing after connecting is closed: idle ones must not fill the listener.
pub const FIRST_MESSAGE: Duration = Duration::from_secs(15);

/// The addresses for the QR code's `l`: this computer's IPv4 address on the network (the one its default route goes
/// out of), then its `.local` name, at most 4.
pub fn lan_addresses(port: u16) -> Vec<String> {
    let mut hosts: Vec<String> = Vec::new();
    // No packet is sent: connecting a UDP socket only picks the interface.
    for probe in ["192.168.0.1:9", "10.0.0.1:9", "8.8.8.8:9"] {
        let address = UdpSocket::bind("0.0.0.0:0").and_then(|socket| socket.connect(probe).and_then(|_| socket.local_addr()));
        if let Ok(SocketAddr::V4(address)) = address {
            let ip = address.ip();
            let text = ip.to_string();
            if !ip.is_loopback() && !ip.is_unspecified() && !ip.is_link_local() && !hosts.contains(&text) {
                hosts.push(text);
            }
        }
    }
    if let Some(name) = local_host_name() {
        hosts.push(name);
    }
    hosts.into_iter().take(4).map(|host| format!("{host}:{port}")).filter(|a| is_lan_address(a)).collect()
}

/// `NAME.local`: what this computer answers to over mDNS.
pub fn local_host_name() -> Option<String> {
    let name = std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).ok()?;
    let name = name.trim();
    (!name.is_empty() && name.bytes().all(|c| c.is_ascii_alphanumeric() || c == b'-')).then(|| format!("{name}.local"))
}

enum Outgoing {
    Text(String),
    Close(u16, String),
}

/// One phone's WebSocket, as the hub sees it: what it sends goes to the socket's own thread.
struct LanConnection {
    id: u64,
    out: Mutex<Sender<Outgoing>>,
}

impl Connection for LanConnection {
    fn id(&self) -> u64 {
        self.id
    }

    fn send(&self, text: String) {
        let _ = self.out.lock().unwrap().send(Outgoing::Text(text));
    }

    fn close(&self, code: u16, reason: &str) {
        let _ = self.out.lock().unwrap().send(Outgoing::Close(code, reason.to_owned()));
    }
}

pub struct LanServer {
    port: u16,
    stop: Arc<AtomicBool>,
    announcement: Option<announce::Announcement>,
}

impl LanServer {
    /// Starts listening on `port` (0 picks a free one; `LAN_PORT` falls back to a free one when taken).
    /// `loopback_only` for tests: nothing outside this computer reaches it. `bonjour`: the name to announce and the
    /// hub id.
    pub fn start(hub: Arc<Mutex<Hub>>, port: u16, loopback_only: bool, bonjour: Option<(&str, &str)>) -> std::io::Result<LanServer> {
        let host = if loopback_only { "127.0.0.1" } else { "0.0.0.0" };
        let listener = TcpListener::bind((host, port)).or_else(|error| if port == 0 { Err(error) } else { TcpListener::bind((host, 0)) })?;
        let port = listener.local_addr()?.port();
        listener.set_nonblocking(true)?;
        let stop = Arc::new(AtomicBool::new(false));
        let open = Arc::new(AtomicUsize::new(0));
        let ids = Arc::new(AtomicU64::new(1));
        let hosts: Arc<Mutex<std::collections::HashMap<std::net::IpAddr, usize>>> = Arc::default();
        {
            let stop = stop.clone();
            std::thread::spawn(move || {
                while !stop.load(Ordering::Relaxed) {
                    match listener.accept() {
                        Ok((stream, from)) => {
                            let host = from.ip();
                            if open.load(Ordering::Relaxed) >= MAX_CONNECTIONS || hosts.lock().unwrap().get(&host).copied().unwrap_or(0) >= MAX_CONNECTIONS_PER_HOST {
                                drop(stream);
                                continue;
                            }
                            open.fetch_add(1, Ordering::Relaxed);
                            *hosts.lock().unwrap().entry(host).or_insert(0) += 1;
                            let (hub, stop, open, hosts, id) = (hub.clone(), stop.clone(), open.clone(), hosts.clone(), ids.fetch_add(1, Ordering::Relaxed));
                            std::thread::spawn(move || {
                                serve(stream, id, &hub, &stop, FIRST_MESSAGE);
                                open.fetch_sub(1, Ordering::Relaxed);
                                let mut hosts = hosts.lock().unwrap();
                                if let Some(count) = hosts.get_mut(&host) {
                                    *count -= 1;
                                    if *count == 0 {
                                        hosts.remove(&host);
                                    }
                                }
                            });
                        }
                        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => std::thread::sleep(Duration::from_millis(50)),
                        Err(_) => std::thread::sleep(Duration::from_millis(200)),
                    }
                }
            });
        }
        let announcement = bonjour.and_then(|(name, hub_id)| announce::Announcement::start(name, hub_id, port));
        Ok(LanServer { port, stop, announcement })
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    /// Whether the network has been told about this server (mDNS).
    pub fn announced(&self) -> bool {
        self.announcement.as_ref().is_some_and(|a| a.registered())
    }

    /// Stops listening and closes every socket.
    pub fn stop(mut self) {
        self.stop.store(true, Ordering::Relaxed);
        self.announcement.take();
    }
}

impl Drop for LanServer {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::Relaxed);
    }
}

fn config() -> WebSocketConfig {
    WebSocketConfig::default().max_message_size(Some(MAX_FRAME_JSON)).max_frame_size(Some(MAX_FRAME_JSON))
}

/// One socket's thread: reads with a short timeout, sends what the hub queued in between.
fn serve(stream: TcpStream, id: u64, hub: &Arc<Mutex<Hub>>, stop: &AtomicBool, first_message: Duration) {
    let _ = stream.set_nonblocking(false);
    let _ = stream.set_nodelay(true);
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let Ok(mut socket) = tungstenite::accept_with_config(stream, Some(config())) else { return };
    let _ = socket.get_ref().set_read_timeout(Some(Duration::from_millis(50)));
    let (sender, receiver) = channel();
    let connection: Arc<dyn Connection> = Arc::new(LanConnection { id, out: Mutex::new(sender) });
    let connected = std::time::Instant::now();
    let mut heard = false;
    loop {
        if stop.load(Ordering::Relaxed) || (!heard && connected.elapsed() >= first_message) {
            let _ = socket.close(None);
            let _ = socket.flush();
            break;
        }
        match socket.read() {
            Ok(Message::Text(text)) => {
                heard = true;
                hub.lock().unwrap().received(text.as_bytes(), &connection)
            }
            Ok(Message::Binary(_)) => connection.close(close::NOT_TEXT, "text only"),
            Ok(Message::Close(_)) => {
                let _ = socket.flush();
                break;
            }
            Ok(_) => {}
            Err(tungstenite::Error::Io(error)) if matches!(error.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
            Err(_) => break,
        }
        if !drain(&mut socket, &receiver) {
            break;
        }
    }
    hub.lock().unwrap().closed(&*connection);
}

/// Sends what is queued; false once the socket is closing or broken.
fn drain(socket: &mut WebSocket<TcpStream>, receiver: &Receiver<Outgoing>) -> bool {
    while let Ok(outgoing) = receiver.try_recv() {
        match outgoing {
            Outgoing::Text(text) => {
                if socket.send(Message::text(text)).is_err() {
                    return false;
                }
            }
            Outgoing::Close(code, reason) => {
                let _ = socket.close(Some(CloseFrame { code: CloseCode::from(code), reason: reason.into() }));
                // Let the close frame go out and the phone answer it.
                let _ = socket.get_ref().set_read_timeout(Some(Duration::from_millis(500)));
                for _ in 0..4 {
                    match socket.read() {
                        Err(tungstenite::Error::ConnectionClosed) | Err(tungstenite::Error::AlreadyClosed) => break,
                        Err(tungstenite::Error::Io(error)) if matches!(error.kind(), std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut) => {}
                        Err(_) => break,
                        Ok(_) => {}
                    }
                }
                return false;
            }
        }
    }
    true
}

/// The mDNS announcement: `DnsServiceRegister` on Windows (the system's own responder, nothing listens in this app);
/// elsewhere nothing yet (the QR code carries the addresses).
mod announce {
    #[cfg(windows)]
    pub use windows::Announcement;

    #[cfg(not(windows))]
    pub struct Announcement;

    #[cfg(not(windows))]
    impl Announcement {
        pub fn start(_name: &str, _hub_id: &str, _port: u16) -> Option<Announcement> {
            None
        }

        pub fn registered(&self) -> bool {
            false
        }
    }

    #[cfg(windows)]
    mod windows {
        use std::sync::atomic::{AtomicBool, Ordering};
        use std::sync::Arc;

        use windows_sys::Win32::Foundation::DNS_REQUEST_PENDING;
        use windows_sys::Win32::NetworkManagement::Dns::{
            DnsServiceConstructInstance, DnsServiceDeRegister, DnsServiceFreeInstance, DnsServiceRegister, DNS_QUERY_REQUEST_VERSION1,
            DNS_SERVICE_CANCEL, DNS_SERVICE_INSTANCE, DNS_SERVICE_REGISTER_REQUEST,
        };

        use super::super::SERVICE_TYPE;

        fn wide(text: &str) -> Vec<u16> {
            text.encode_utf16().chain(std::iter::once(0)).collect()
        }

        /// The instance it is given is not freed here: whether it is a copy or the one registered is not documented,
        /// and freeing the registered one would break the deregistration (a few hundred bytes per start, kept).
        unsafe extern "system" fn registered(status: u32, context: *const core::ffi::c_void, _instance: *const DNS_SERVICE_INSTANCE) {
            if status == 0 && !context.is_null() {
                (*(context as *const AtomicBool)).store(true, Ordering::Relaxed);
            }
        }

        unsafe extern "system" fn deregistered(_status: u32, _context: *const core::ffi::c_void, _instance: *const DNS_SERVICE_INSTANCE) {}

        pub struct Announcement {
            instance: *mut DNS_SERVICE_INSTANCE,
            done: Arc<AtomicBool>,
        }

        // The instance is only touched to register and deregister it.
        unsafe impl Send for Announcement {}
        unsafe impl Sync for Announcement {}

        impl Announcement {
            /// `<name>._aihubbar._tcp.local` on this computer's `.local` name, TXT `h=<hub id>`, `v=1`.
            pub fn start(name: &str, hub_id: &str, port: u16) -> Option<Announcement> {
                let host = super::super::local_host_name()?;
                // An instance name is one DNS label: no dots, at most 63 bytes.
                let mut label: String = name.replace('.', " ").trim().to_owned();
                while label.len() > 63 {
                    label.pop();
                }
                let service = wide(&format!("{label}.{SERVICE_TYPE}.local"));
                let host = wide(&host);
                let keys = [wide("h"), wide("v")];
                let values = [wide(hub_id), wide("1")];
                let key_pointers: Vec<*const u16> = keys.iter().map(|k| k.as_ptr()).collect();
                let value_pointers: Vec<*const u16> = values.iter().map(|v| v.as_ptr()).collect();
                let instance = unsafe {
                    DnsServiceConstructInstance(
                        service.as_ptr(),
                        host.as_ptr(),
                        std::ptr::null(),
                        std::ptr::null(),
                        port,
                        0,
                        0,
                        2,
                        key_pointers.as_ptr(),
                        value_pointers.as_ptr(),
                    )
                };
                if instance.is_null() {
                    return None;
                }
                let done = Arc::new(AtomicBool::new(false));
                // Kept alive for good: Windows may call back after the deregistration.
                let context = Arc::into_raw(done.clone()) as *mut core::ffi::c_void;
                let request = DNS_SERVICE_REGISTER_REQUEST {
                    Version: DNS_QUERY_REQUEST_VERSION1,
                    InterfaceIndex: 0,
                    pServiceInstance: instance,
                    pRegisterCompletionCallback: Some(registered),
                    pQueryContext: context,
                    hCredentials: std::ptr::null_mut(),
                    unicastEnabled: 0,
                };
                let mut cancel = DNS_SERVICE_CANCEL::default();
                let status = unsafe { DnsServiceRegister(&request, &mut cancel) };
                if status != DNS_REQUEST_PENDING as u32 {
                    unsafe { DnsServiceFreeInstance(instance) };
                    return None;
                }
                Some(Announcement { instance, done })
            }

            pub fn registered(&self) -> bool {
                self.done.load(Ordering::Relaxed)
            }
        }

        impl Drop for Announcement {
            fn drop(&mut self) {
                let request = DNS_SERVICE_REGISTER_REQUEST {
                    Version: DNS_QUERY_REQUEST_VERSION1,
                    InterfaceIndex: 0,
                    pServiceInstance: self.instance,
                    pRegisterCompletionCallback: Some(deregistered),
                    pQueryContext: std::ptr::null_mut(),
                    hCredentials: std::ptr::null_mut(),
                    unicastEnabled: 0,
                };
                unsafe {
                    DnsServiceDeRegister(&request, std::ptr::null_mut());
                }
            }
        }
    }
}
