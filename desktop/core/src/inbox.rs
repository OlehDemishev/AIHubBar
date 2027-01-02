//! Writing into a Claude Code session open elsewhere on this computer (docs/specs/SPEC-session-window.md, «Windows: how
//! the token gets to the app»; the Mac's `SessionInbox`). Claude Code listens on a named pipe and takes a message only
//! after the session's token, which it gives to its hooks. The hook hands pipe and token to the running app over a pipe
//! of the app's own; each side looks who is at the other end first. The token stays in memory: never in a file, the log,
//! «Журнал», a crash report or the phone protocol. The agent reads such a message as another process's, not as the
//! person's: it gives no permission and runs no «/» command.

use std::collections::HashMap;
use std::sync::Mutex;

use serde_json::{json, Value};

use crate::sessions::{Session, State};

/// In front of every message: who wrote it, for the agent, and how the transcript tells it back (`transcript`).
pub const PREFIX: &str = "From AI Hub Bar: ";
pub const MAX_TEXT: usize = 16_000;
/// The longest line the hook hands over.
#[cfg(windows)]
const MAX_LINE: usize = 2048;

/// A session's token: prints as `***`, overwritten when it goes.
pub struct Token(Vec<u8>);

impl Token {
    fn text(&self) -> &str {
        std::str::from_utf8(&self.0).unwrap_or("")
    }
}

impl std::fmt::Debug for Token {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("***")
    }
}

impl Drop for Token {
    fn drop(&mut self) {
        wipe(&mut self.0);
    }
}

/// Overwrites bytes that held a token.
fn wipe(bytes: &mut [u8]) {
    for byte in bytes {
        // Volatile, or the compiler leaves out a write nobody reads.
        unsafe { std::ptr::write_volatile(byte, 0) };
    }
}

/// What the hook says to the app: one line of JSON.
#[derive(Debug)]
pub struct Handover {
    pub session: String,
    /// The session's Claude process.
    pub pid: u32,
    /// The pipe it listens on.
    pub pipe: String,
    pub token: Token,
}

impl Handover {
    pub fn new(session: &str, pid: u32, pipe: &str, token: String) -> Option<Handover> {
        let token = Token(token.into_bytes());
        let valid = crate::approvals::is_valid_id(session)
            && pid > 0
            && is_pipe(pipe)
            && (1..=256).contains(&token.0.len())
            && token.0.iter().all(u8::is_ascii_graphic);
        valid.then(|| Handover { session: session.to_owned(), pid, pipe: pipe.to_owned(), token })
    }

    #[cfg(any(windows, test))]
    fn line(&self) -> Vec<u8> {
        format!("{}\n", json!({"session": self.session, "pid": self.pid, "pipe": self.pipe, "token": self.token.text()})).into_bytes()
    }

    #[cfg(any(windows, test))]
    fn parse(line: &[u8]) -> Option<Handover> {
        let Value::Object(mut object) = serde_json::from_slice::<Value>(line).ok()? else { return None };
        let Some(Value::String(token)) = object.remove("token") else { return None };
        let text = |key: &str| object.get(key).and_then(Value::as_str);
        Handover::new(text("session")?, u32::try_from(object.get("pid")?.as_u64()?).ok()?, text("pipe")?, token)
    }
}

/// A pipe of this computer by name, and nothing else: no file, no other computer's (`\\server\pipe\…`).
fn is_pipe(path: &str) -> bool {
    path.strip_prefix(r"\\.\pipe\").or_else(|| path.strip_prefix(r"\\?\pipe\")).is_some_and(|name| {
        (1..=200).contains(&name.len()) && !name.contains("..") && name.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'\\' | b'-' | b'_' | b'.'))
    })
}

/// The text as it is sent: trimmed, at most `MAX_TEXT`, with no control characters but the line break and the tab — a
/// terminal shows the message.
fn cleaned(text: &str) -> String {
    let plain: String = text.replace("\r\n", "\n").chars().filter(|c| !c.is_control() || matches!(c, '\n' | '\t')).collect();
    plain.trim().chars().take(MAX_TEXT).collect::<String>().trim().to_owned()
}

/// The line that goes into the session's pipe; None for an empty text.
pub fn message(text: &str) -> Option<String> {
    let text = cleaned(text);
    if text.is_empty() {
        return None;
    }
    let line = json!({"type": "user", "message": {"role": "user", "content": format!("{PREFIX}{text}")}}).to_string();
    // JSON allows these two as they are; some line readers would break the line at them, so they go escaped.
    Some(line.replace('\u{2028}', "\\u2028").replace('\u{2029}', "\\u2029") + "\n")
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Failure {
    /// Its token isn't here, or the process is gone.
    Unknown,
    /// Something else listens there: nothing was written to it.
    WrongProcess,
    Refused,
}

/// A process held open, so its number can't pass to another one while its token is kept.
#[derive(Debug)]
struct Process {
    #[cfg(windows)]
    handle: std::os::windows::io::OwnedHandle,
}

struct Kept {
    pid: u32,
    pipe: String,
    token: Token,
    process: Process,
}

/// The tokens of the sessions open now, one for each, in memory only.
#[derive(Default)]
pub struct Tokens(Mutex<HashMap<String, Kept>>);

impl Tokens {
    /// Keeps what a hook handed over; the session's earlier token goes.
    pub fn keep(&self, handover: Handover) {
        let Some(process) = Process::open(handover.pid) else { return };
        let mut kept = self.0.lock().unwrap();
        kept.retain(|_, one| one.process.is_running());
        kept.insert(handover.session, Kept { pid: handover.pid, pipe: handover.pipe, token: handover.token, process });
    }

    /// Wipes the tokens of processes that are gone.
    pub fn prune(&self) {
        self.0.lock().unwrap().retain(|_, one| one.process.is_running());
    }

    fn has(&self, id: &str, pid: u32) -> bool {
        self.0.lock().unwrap().get(id).is_some_and(|one| one.pid == pid && one.process.is_running())
    }

    /// Whether this session of `all` takes a message. Sessions AI Hub Bar runs are the caller's to leave out.
    pub fn takes(&self, session: &Session, state: State, all: &[(Session, State)]) -> bool {
        may_take(session, state, all) && session.claude_pid.is_some_and(|pid| self.has(&session.id, pid))
    }

    /// Writes the person's text into the open session. Ok once Claude Code has it, which is not yet that the agent read it.
    pub fn send(&self, id: &str, text: &str) -> Result<(), Failure> {
        let message = message(text).ok_or(Failure::Refused)?;
        // The lock is not held while the other end is waited for.
        let (pid, pipe, mut auth) = {
            let kept = self.0.lock().unwrap();
            let one = kept.get(id).filter(|one| one.process.is_running()).ok_or(Failure::Unknown)?;
            (one.pid, one.pipe.clone(), format!("{}\n", json!({"type": "auth", "token": one.token.text()})).into_bytes())
        };
        let sent = deliver(&pipe, pid, &auth, message.as_bytes());
        wipe(&mut auth);
        sent
    }
}

/// Everything but the token. A session that skips permission prompts never takes one: with the session's own token
/// Claude Code would not hold the message for approval there, as it does with a stranger's. Nor does one whose mode isn't
/// known.
fn may_take(session: &Session, state: State, all: &[(Session, State)]) -> bool {
    let pid = session.claude_pid.filter(|pid| *pid > 0);
    state != State::Ended
        && pid.is_some()
        && matches!(session.agent.as_deref(), None | Some("claude"))
        && session.permission_mode.as_deref().is_some_and(|mode| mode != "bypassPermissions")
        // One process that moved to another conversation: the text would land in the wrong one.
        && !all.iter().any(|(other, _)| other.id != session.id && other.claude_pid == pid && other.updated_at > session.updated_at)
}

#[cfg(windows)]
pub use pipe::{hand_over, listen};
#[cfg(windows)]
use pipe::deliver;

#[cfg(not(windows))]
mod elsewhere {
    //! Only Windows wants the token; the other systems' inboxes are the Mac app's business.
    use super::*;

    impl Process {
        pub(super) fn open(_pid: u32) -> Option<Process> {
            None
        }
        pub(super) fn is_running(&self) -> bool {
            false
        }
    }

    pub(super) fn deliver(_pipe: &str, _pid: u32, _auth: &[u8], _message: &[u8]) -> Result<(), Failure> {
        Err(Failure::Unknown)
    }

    pub fn hand_over(_handover: &Handover) {}

    pub fn listen(_keep: impl Fn(Handover) + Send + Sync + 'static) -> std::io::Result<()> {
        Err(std::io::ErrorKind::Unsupported.into())
    }
}
#[cfg(not(windows))]
use elsewhere::deliver;
#[cfg(not(windows))]
pub use elsewhere::{hand_over, listen};

#[cfg(windows)]
mod pipe {
    use super::*;
    use std::io;
    use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
    use std::path::{Path, PathBuf};
    use std::sync::Arc;
    use std::time::{Duration, Instant};
    use windows_sys::Win32::Foundation::{
        CloseHandle, LocalFree, ERROR_IO_PENDING, ERROR_PIPE_BUSY, ERROR_PIPE_CONNECTED, GENERIC_READ, GENERIC_WRITE, INVALID_HANDLE_VALUE, WAIT_OBJECT_0, WAIT_TIMEOUT,
    };
    use windows_sys::Win32::Security::Authorization::{ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW, SDDL_REVISION_1};
    use windows_sys::Win32::Security::{GetTokenInformation, TokenUser, SECURITY_ATTRIBUTES, TOKEN_QUERY, TOKEN_USER};
    use windows_sys::Win32::Storage::FileSystem::{
        CreateFileW, ReadFile, WriteFile, FILE_FLAG_FIRST_PIPE_INSTANCE, FILE_FLAG_OVERLAPPED, OPEN_EXISTING, PIPE_ACCESS_DUPLEX, SECURITY_IDENTIFICATION, SECURITY_SQOS_PRESENT,
    };
    use windows_sys::Win32::System::Pipes::{
        ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe, GetNamedPipeClientProcessId, GetNamedPipeServerProcessId, WaitNamedPipeW, PIPE_READMODE_BYTE,
        PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PIPE_UNLIMITED_INSTANCES, PIPE_WAIT,
    };
    use windows_sys::Win32::System::Threading::{
        CreateEventW, GetCurrentProcess, OpenProcess, OpenProcessToken, QueryFullProcessImageNameW, WaitForSingleObject, INFINITE, PROCESS_QUERY_LIMITED_INFORMATION,
        PROCESS_SYNCHRONIZE,
    };
    use windows_sys::Win32::System::IO::{CancelIoEx, GetOverlappedResult, OVERLAPPED};

    /// How long the hook may take over all of it: it never holds Claude up.
    const HOOK_PATIENCE: Duration = Duration::from_millis(200);
    /// How long a session's pipe may take to open and to take the text.
    const PATIENCE: Duration = Duration::from_secs(2);
    /// Claude Code closes at once when the token isn't right, and says nothing when it is.
    const AUTH_WAIT: Duration = Duration::from_millis(250);

    fn wide(text: &str) -> Vec<u16> {
        text.encode_utf16().chain([0]).collect()
    }

    impl Process {
        pub(super) fn open(pid: u32) -> Option<Process> {
            let handle = unsafe { OpenProcess(PROCESS_SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, 0, pid) };
            let process = (!handle.is_null()).then(|| Process { handle: unsafe { OwnedHandle::from_raw_handle(handle) } })?;
            process.is_running().then_some(process)
        }

        pub(super) fn is_running(&self) -> bool {
            unsafe { WaitForSingleObject(self.handle.as_raw_handle(), 0) == WAIT_TIMEOUT }
        }

        /// The program it runs.
        fn program(&self) -> Option<PathBuf> {
            let mut buffer = vec![0u16; 32_768];
            let mut length = buffer.len() as u32;
            let ok = unsafe { QueryFullProcessImageNameW(self.handle.as_raw_handle(), 0, buffer.as_mut_ptr(), &mut length) } != 0;
            ok.then(|| PathBuf::from(String::from_utf16_lossy(&buffer[..length as usize])))
        }
    }

    fn same_file(a: &Path, b: &Path) -> bool {
        match (a.canonicalize(), b.canonicalize()) {
            (Ok(a), Ok(b)) => a.to_string_lossy().eq_ignore_ascii_case(&b.to_string_lossy()),
            _ => false,
        }
    }

    /// A program of the app's own folder.
    fn beside(name: &str) -> Option<PathBuf> {
        Some(std::env::current_exe().ok()?.with_file_name(name))
    }

    /// This user's identifier, `S-1-5-21-…`.
    fn user_sid() -> io::Result<String> {
        unsafe {
            let mut token = std::ptr::null_mut();
            if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
                return Err(io::Error::last_os_error());
            }
            let token = OwnedHandle::from_raw_handle(token);
            // `u64` for the alignment the structure wants.
            let mut buffer = [0u64; 64];
            let mut length = 0;
            if GetTokenInformation(token.as_raw_handle(), TokenUser, buffer.as_mut_ptr().cast(), std::mem::size_of_val(&buffer) as u32, &mut length) == 0 {
                return Err(io::Error::last_os_error());
            }
            let mut text = std::ptr::null_mut();
            if ConvertSidToStringSidW((*buffer.as_ptr().cast::<TOKEN_USER>()).User.Sid, &mut text) == 0 {
                return Err(io::Error::last_os_error());
            }
            let length = (0..).take_while(|&i| *text.add(i) != 0).count();
            let sid = String::from_utf16_lossy(std::slice::from_raw_parts(text, length));
            LocalFree(text.cast());
            Ok(sid)
        }
    }

    fn name_for(sid: &str) -> String {
        format!(r"\\.\pipe\AIHubBar-inbox-{sid}")
    }

    /// One reading or writing that ends by `deadline`, called off when it doesn't. None — too late or broken; 0 — closed.
    enum Io {
        Done(usize),
        Late,
        Closed,
    }

    struct Event(OwnedHandle);

    impl Event {
        fn new() -> io::Result<Event> {
            let handle = unsafe { CreateEventW(std::ptr::null(), 1, 0, std::ptr::null()) };
            if handle.is_null() { Err(io::Error::last_os_error()) } else { Ok(Event(unsafe { OwnedHandle::from_raw_handle(handle) })) }
        }
    }

    /// Runs one overlapped call and waits for it. Whatever happens, nothing of it is pending when this returns: the
    /// buffer and the structure may go.
    fn overlapped(pipe: &OwnedHandle, wait: Option<Instant>, call: impl FnOnce(*mut OVERLAPPED) -> i32) -> Io {
        let Ok(event) = Event::new() else { return Io::Closed };
        let mut state: OVERLAPPED = unsafe { std::mem::zeroed() };
        state.hEvent = event.0.as_raw_handle();
        let raw = pipe.as_raw_handle();
        if call(&mut state) == 0 {
            match io::Error::last_os_error().raw_os_error().map(|code| code as u32) {
                Some(ERROR_IO_PENDING) => {}
                Some(ERROR_PIPE_CONNECTED) => return Io::Done(0),
                _ => return Io::Closed,
            }
        }
        let time = wait.map_or(INFINITE, |until| until.saturating_duration_since(Instant::now()).as_millis() as u32);
        let in_time = unsafe { WaitForSingleObject(state.hEvent, time) } == WAIT_OBJECT_0;
        if !in_time {
            unsafe { CancelIoEx(raw, &state) };
        }
        let mut count = 0;
        // Waits for the cancelled call to end too; it may have finished meanwhile.
        let ok = unsafe { GetOverlappedResult(raw, &state, &mut count, 1) } != 0;
        match (ok, in_time) {
            (true, _) => Io::Done(count as usize),
            (false, false) => Io::Late,
            (false, true) => Io::Closed,
        }
    }

    fn write_all(pipe: &OwnedHandle, mut bytes: &[u8], until: Instant) -> bool {
        while !bytes.is_empty() {
            let size = bytes.len() as u32;
            match overlapped(pipe, Some(until), |state| unsafe { WriteFile(pipe.as_raw_handle(), bytes.as_ptr(), size, std::ptr::null_mut(), state) }) {
                Io::Done(count) if count > 0 => bytes = &bytes[count..],
                _ => return false,
            }
        }
        true
    }

    fn read_some(pipe: &OwnedHandle, buffer: &mut [u8], until: Instant) -> Io {
        let (pointer, size) = (buffer.as_mut_ptr(), buffer.len() as u32);
        overlapped(pipe, Some(until), |state| unsafe { ReadFile(pipe.as_raw_handle(), pointer, size, std::ptr::null_mut(), state) })
    }

    /// Opens a pipe as a client that can be looked at, but not acted for, by the other end.
    fn connect(name: &str, until: Instant) -> Option<OwnedHandle> {
        let name = wide(name);
        loop {
            let handle = unsafe {
                CreateFileW(
                    name.as_ptr(),
                    GENERIC_READ | GENERIC_WRITE,
                    0,
                    std::ptr::null(),
                    OPEN_EXISTING,
                    FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION,
                    std::ptr::null_mut(),
                )
            };
            if handle != INVALID_HANDLE_VALUE {
                return Some(unsafe { OwnedHandle::from_raw_handle(handle) });
            }
            let busy = io::Error::last_os_error().raw_os_error() == Some(ERROR_PIPE_BUSY as i32);
            let left = until.saturating_duration_since(Instant::now()).as_millis() as u32;
            // Zero would stand for the server's own default wait.
            if !busy || left == 0 || unsafe { WaitNamedPipeW(name.as_ptr(), left) } == 0 {
                return None;
            }
        }
    }

    fn server_of(pipe: &OwnedHandle) -> Option<u32> {
        let mut pid = 0;
        (unsafe { GetNamedPipeServerProcessId(pipe.as_raw_handle(), &mut pid) } != 0).then_some(pid)
    }

    /// From the hook: gives the running app the session's pipe and token. Without the app, or when somebody else listens
    /// under its name, nothing is said.
    pub fn hand_over(handover: &Handover) {
        if let (Ok(sid), Some(app)) = (user_sid(), beside("AIHubBar.exe")) {
            hand_over_to(&name_for(&sid), &app, handover);
        }
    }

    fn hand_over_to(name: &str, app: &Path, handover: &Handover) -> bool {
        let until = Instant::now() + HOOK_PATIENCE;
        let Some(pipe) = connect(name, until) else { return false };
        let is_app = server_of(&pipe).and_then(Process::open).and_then(|p| p.program()).is_some_and(|program| same_file(&program, app));
        if !is_app {
            return false;
        }
        let mut line = handover.line();
        let written = write_all(&pipe, &line, until);
        wipe(&mut line);
        // The app looks at this process before it reads: stay until it closes.
        written && !matches!(read_some(&pipe, &mut [0u8; 1], until), Io::Done(1..))
    }

    /// In the app: takes what this app's hooks hand over, for as long as it runs. An error — somebody has the name
    /// already, and then nothing is taken at all.
    pub fn listen(keep: impl Fn(Handover) + Send + Sync + 'static) -> io::Result<()> {
        let sid = user_sid()?;
        let hook = beside("claudepult-hook.exe").ok_or(io::ErrorKind::NotFound)?;
        listen_at(&name_for(&sid), &sid, move |client, claude| is_hook_of(client, claude, &hook), keep)
    }

    fn listen_at(name: &str, sid: &str, trusted: impl Fn(u32, u32) -> bool + Send + Sync + 'static, keep: impl Fn(Handover) + Send + Sync + 'static) -> io::Result<()> {
        let mut next = instance(name, sid, true)?;
        let (name, sid) = (name.to_owned(), sid.to_owned());
        let shared = Arc::new((trusted, keep));
        std::thread::spawn(move || loop {
            let connected = matches!(overlapped(&next, None, |state| unsafe { ConnectNamedPipe(next.as_raw_handle(), state) }), Io::Done(_));
            // The next one stands before this one is served: the name is never free, and another hook doesn't wait.
            let fresh = loop {
                match instance(&name, &sid, false) {
                    Ok(pipe) => break pipe,
                    Err(_) => std::thread::sleep(Duration::from_millis(200)),
                }
            };
            let pipe = std::mem::replace(&mut next, fresh);
            if connected {
                let shared = shared.clone();
                std::thread::spawn(move || {
                    if let Some(handover) = receive(&pipe, &shared.0) {
                        (shared.1)(handover);
                    }
                    unsafe { DisconnectNamedPipe(pipe.as_raw_handle()) };
                });
            }
        });
        Ok(())
    }

    /// The app's pipe: this user's programs on this computer only, and none of lowered trust (a browser's sandbox).
    fn instance(name: &str, sid: &str, first: bool) -> io::Result<OwnedHandle> {
        let rules = wide(&format!("D:P(A;;GA;;;{sid})S:(ML;;NWNRNX;;;ME)"));
        unsafe {
            let mut descriptor = std::ptr::null_mut();
            if ConvertStringSecurityDescriptorToSecurityDescriptorW(rules.as_ptr(), SDDL_REVISION_1, &mut descriptor, std::ptr::null_mut()) == 0 {
                return Err(io::Error::last_os_error());
            }
            let attributes = SECURITY_ATTRIBUTES { nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32, lpSecurityDescriptor: descriptor, bInheritHandle: 0 };
            let handle = CreateNamedPipeW(
                wide(name).as_ptr(),
                PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | if first { FILE_FLAG_FIRST_PIPE_INSTANCE } else { 0 },
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                PIPE_UNLIMITED_INSTANCES,
                MAX_LINE as u32,
                MAX_LINE as u32,
                0,
                &attributes,
            );
            let result = if handle == INVALID_HANDLE_VALUE { Err(io::Error::last_os_error()) } else { Ok(OwnedHandle::from_raw_handle(handle)) };
            LocalFree(descriptor);
            result
        }
    }

    /// One line, from a program that is this app's hook and was started by the Claude it speaks for.
    fn receive(pipe: &OwnedHandle, trusted: &dyn Fn(u32, u32) -> bool) -> Option<Handover> {
        let until = Instant::now() + Duration::from_secs(1);
        let mut buffer = [0u8; MAX_LINE];
        let mut filled = 0;
        while filled < buffer.len() && !buffer[..filled].contains(&b'\n') {
            match read_some(pipe, &mut buffer[filled..], until) {
                Io::Done(count) if count > 0 => filled += count,
                _ => break,
            }
        }
        let line = buffer[..filled].iter().position(|&b| b == b'\n');
        let handover = line.and_then(|end| Handover::parse(&buffer[..end]));
        wipe(&mut buffer);
        let mut client = 0;
        let named = unsafe { GetNamedPipeClientProcessId(pipe.as_raw_handle(), &mut client) } != 0;
        handover.filter(|handover| named && trusted(client, handover.pid))
    }

    fn is_hook_of(client: u32, claude: u32, hook: &Path) -> bool {
        Process::open(client).and_then(|p| p.program()).is_some_and(|program| same_file(&program, hook))
            && Process::open(claude).and_then(|p| p.program()).and_then(|p| p.file_stem().map(|s| s.eq_ignore_ascii_case("claude"))) == Some(true)
            && comes_from(client, claude)
    }

    /// `parent` stands at most five steps above the process, as the hook looks for it.
    fn comes_from(pid: u32, parent: u32) -> bool {
        let parents = parents();
        let mut at = pid;
        for _ in 0..6 {
            match parents.get(&at) {
                Some(&above) if above == parent => return true,
                Some(&above) if above != 0 && above != at => at = above,
                _ => return false,
            }
        }
        false
    }

    fn parents() -> HashMap<u32, u32> {
        use windows_sys::Win32::System::Diagnostics::ToolHelp::{CreateToolhelp32Snapshot, Process32FirstW, Process32NextW, PROCESSENTRY32W, TH32CS_SNAPPROCESS};
        let mut found = HashMap::new();
        unsafe {
            let snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
            if snapshot == INVALID_HANDLE_VALUE {
                return found;
            }
            let mut entry: PROCESSENTRY32W = std::mem::zeroed();
            entry.dwSize = std::mem::size_of::<PROCESSENTRY32W>() as u32;
            let mut more = Process32FirstW(snapshot, &mut entry) != 0;
            while more {
                found.insert(entry.th32ProcessID, entry.th32ParentProcessID);
                more = Process32NextW(snapshot, &mut entry) != 0;
            }
            CloseHandle(snapshot);
        }
        found
    }

    /// Writes the message into the session's pipe, only if the very process of the session listens there.
    pub(super) fn deliver(name: &str, pid: u32, auth: &[u8], message: &[u8]) -> Result<(), Failure> {
        let until = Instant::now() + PATIENCE;
        let pipe = connect(name, until).ok_or(Failure::Refused)?;
        if server_of(&pipe) != Some(pid) {
            return Err(Failure::WrongProcess);
        }
        if !write_all(&pipe, auth, until) || !matches!(read_some(&pipe, &mut [0u8; 64], Instant::now() + AUTH_WAIT), Io::Late | Io::Done(1..)) {
            return Err(Failure::Refused);
        }
        if !write_all(&pipe, message, until) {
            return Err(Failure::Refused);
        }
        // Our end stays a moment, for Claude Code to have read the line.
        let _ = read_some(&pipe, &mut [0u8; 64], Instant::now() + AUTH_WAIT);
        Ok(())
    }

    #[cfg(test)]
    mod tests {
        use super::super::tests::SESSION;
        use super::*;
        use std::sync::mpsc;

        fn free_name(what: &str) -> String {
            format!(r"\\.\pipe\AIHubBar-test-{what}-{}", std::process::id())
        }
        fn handover(token: &str) -> Handover {
            Handover::new(SESSION, std::process::id(), r"\\.\pipe\LOCAL\cc-msg-1", token.into()).unwrap()
        }

        #[test]
        fn the_hook_hands_the_token_over_and_only_to_the_app() {
            let (name, sid) = (free_name("hand"), user_sid().unwrap());
            assert!(sid.starts_with("S-1-"), "{sid}");
            let me = std::env::current_exe().unwrap();
            assert!(!hand_over_to(&name, &me, &handover("none")), "no app runs");
            let (sender, taken) = mpsc::channel();
            listen_at(&name, &sid, |client, _| client == std::process::id(), move |h| sender.send(h).unwrap()).unwrap();
            assert!(listen_at(&name, &sid, |_, _| true, |_| {}).is_err(), "the name is taken");
            // Several at once, as the hooks of several sessions.
            let threads: Vec<_> = (0..6)
                .map(|i| {
                    let (name, me) = (name.clone(), me.clone());
                    std::thread::spawn(move || hand_over_to(&name, &me, &handover(&format!("t{i}"))))
                })
                .collect();
            let given = threads.into_iter().filter(|_| true).map(|t| t.join().unwrap()).filter(|ok| *ok).count();
            let mut tokens: Vec<String> = (0..given).map(|_| taken.recv_timeout(Duration::from_secs(5)).unwrap().token.text().to_owned()).collect();
            tokens.sort();
            assert_eq!(tokens, ["t0", "t1", "t2", "t3", "t4", "t5"]);
            // Another program under the app's name hears nothing.
            assert!(!hand_over_to(&name, Path::new(r"C:\Windows\explorer.exe"), &handover("secret")));
            assert!(taken.recv_timeout(Duration::from_millis(300)).is_err());
        }

        #[test]
        fn a_stranger_s_token_is_not_taken() {
            let (name, sid) = (free_name("stranger"), user_sid().unwrap());
            let (sender, taken) = mpsc::channel();
            let hook = beside("claudepult-hook.exe").unwrap();
            listen_at(&name, &sid, move |client, claude| is_hook_of(client, claude, &hook), move |h| sender.send(h).unwrap()).unwrap();
            hand_over_to(&name, &std::env::current_exe().unwrap(), &handover("x"));
            assert!(taken.recv_timeout(Duration::from_millis(500)).is_err());
            // And this process does come from the one that started it.
            let parent = parents()[&std::process::id()];
            assert!(comes_from(std::process::id(), parent) && !comes_from(parent, std::process::id()));
        }

        /// A stand-in for Claude Code's pipe: closes on a wrong first line, else keeps the next.
        fn claude(name: &str, token: &'static str) -> mpsc::Receiver<String> {
            let (sender, lines) = mpsc::channel();
            let sid = user_sid().unwrap();
            let pipe = instance(name, &sid, true).unwrap();
            std::thread::spawn(move || {
                overlapped(&pipe, None, |state| unsafe { ConnectNamedPipe(pipe.as_raw_handle(), state) });
                let mut text = Vec::new();
                let mut buffer = [0u8; 4096];
                let until = Instant::now() + Duration::from_secs(5);
                while let Io::Done(count @ 1..) = read_some(&pipe, &mut buffer, until) {
                    text.extend_from_slice(&buffer[..count]);
                    let all = String::from_utf8(text.clone()).unwrap();
                    let first = all.lines().next().unwrap_or("");
                    if all.contains('\n') && first != format!(r#"{{"token":"{token}","type":"auth"}}"#) {
                        unsafe { DisconnectNamedPipe(pipe.as_raw_handle()) };
                        return;
                    }
                    if let Some(message) = all.lines().nth(1).filter(|_| all.matches('\n').count() > 1) {
                        sender.send(message.to_owned()).unwrap();
                    }
                }
            });
            lines
        }

        #[test]
        fn a_message_goes_to_the_session_s_process_after_its_token() {
            let tokens = Tokens::default();
            assert_eq!(tokens.send(SESSION, "hi"), Err(Failure::Unknown));
            let keep = |name: &str, token: &str| tokens.keep(Handover::new(SESSION, std::process::id(), name, token.into()).unwrap());
            let (right, wrong) = (free_name("right"), free_name("wrong"));
            let heard = claude(&right, "good");
            keep(&right, "good");
            let long = "я".repeat(MAX_TEXT);
            assert_eq!(tokens.send(SESSION, &long), Ok(()));
            assert_eq!(heard.recv_timeout(Duration::from_secs(5)).unwrap() + "\n", message(&long).unwrap());

            let heard = claude(&wrong, "good");
            keep(&wrong, "bad");
            assert_eq!(tokens.send(SESSION, "hi"), Err(Failure::Refused));
            assert!(heard.recv_timeout(Duration::from_millis(300)).is_err());

            // The pipe of another process: nothing is written.
            let other = free_name("other");
            let heard = claude(&other, "good");
            assert_eq!(deliver(&other, std::process::id() + 1, b"a\n", b"b\n"), Err(Failure::WrongProcess));
            assert!(heard.recv_timeout(Duration::from_millis(300)).is_err());
        }

        #[test]
        fn a_token_goes_with_its_process() {
            let mut child = crate::command::command("ping").args(["-n", "30", "127.0.0.1"]).stdout(std::process::Stdio::null()).spawn().unwrap();
            let tokens = Tokens::default();
            tokens.keep(Handover::new(SESSION, child.id(), r"\\.\pipe\x", "t".into()).unwrap());
            assert!(tokens.has(SESSION, child.id()) && !tokens.has(SESSION, child.id() + 1));
            child.kill().unwrap();
            child.wait().unwrap();
            assert!(!tokens.has(SESSION, child.id()));
            tokens.prune();
            assert!(tokens.0.lock().unwrap().is_empty());
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(super) const SESSION: &str = "c02e5422-70e4-436d-8e17-101765ec2ee7";

    #[test]
    fn a_handover_is_one_line_and_hides_its_token() {
        let pipe = r"\\.\pipe\LOCAL\cc-msg-4c72eca6";
        let given = Handover::new(SESSION, 42, pipe, "se-cr_et".into()).unwrap();
        let line = given.line();
        assert_eq!(line.iter().filter(|b| **b == b'\n').count(), 1);
        let read = Handover::parse(&line).unwrap();
        assert_eq!((read.session.as_str(), read.pid, read.pipe.as_str(), read.token.text()), (SESSION, 42, pipe, "se-cr_et"));
        let printed = format!("{read:?}");
        assert!(printed.contains("***") && !printed.contains("se-cr_et"), "{printed}");
        for bad in [r"C:\Users\x\a.txt", r"\\server\pipe\x", r"\\.\pipe\", r"\\.\pipe\..\x", r"\\.\PhysicalDrive0", "/tmp/a.sock", "\\\\.\\pipe\\a\nb"] {
            assert!(Handover::new(SESSION, 42, bad, "t".into()).is_none(), "{bad}");
        }
        assert!(Handover::new("../x", 42, pipe, "t".into()).is_none());
        assert!(Handover::new(SESSION, 0, pipe, "t".into()).is_none());
        assert!(Handover::new(SESSION, 42, pipe, String::new()).is_none() && Handover::new(SESSION, 42, pipe, "a b".into()).is_none());
        assert!(Handover::parse(b"not json").is_none() && Handover::parse(br#"{"session":"a"}"#).is_none());
    }

    #[test]
    fn a_message_is_the_macs() {
        assert_eq!(message(" a\r\nb\u{1b}[31m\u{2028} ").unwrap(), "{\"message\":{\"content\":\"From AI Hub Bar: a\\nb[31m\",\"role\":\"user\"},\"type\":\"user\"}\n");
        assert_eq!(message("x\u{2028}y").unwrap().matches("\\u2028").count(), 1);
        assert_eq!(message(" \n"), None);
        assert!(message(&"я".repeat(MAX_TEXT + 9)).unwrap().matches('я').count() == MAX_TEXT);
    }

    #[test]
    fn a_session_takes_a_message_only_when_it_asks_for_permissions() {
        let session = |id: &str, more: &str, at: &str| Session::parse(&format!(r#"{{"session_id":"{id}","state":"done","claude_pid":7,"updated_at":"2027-01-02T10:00:{at}Z"{more}}}"#)).unwrap();
        let asks = r#","permission_mode":"default""#;
        let open = session("a", asks, "05");
        let takes = |s: &Session, state, all: &[(Session, State)]| may_take(s, state, all);
        assert!(takes(&open, State::Done, &[(open.clone(), State::Done)]));
        assert!(!takes(&open, State::Ended, &[]));
        assert!(!takes(&session("a", r#","permission_mode":"bypassPermissions""#, "05"), State::Done, &[]), "it would act without asking");
        assert!(!takes(&session("a", "", "05"), State::Done, &[]), "the mode isn't known");
        assert!(!takes(&session("a", r#","permission_mode":"default","agent":"codex""#, "05"), State::Done, &[]));
        // The same process went over to another conversation.
        assert!(!takes(&open, State::Done, &[(session("b", asks, "09"), State::Done)]));
        assert!(takes(&open, State::Done, &[(session("b", asks, "01"), State::Done)]));
        // No token: none of them takes anything.
        assert!(!Tokens::default().takes(&open, State::Done, &[]));
    }
}
