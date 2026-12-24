//! Status over a unix socket, served by `duodot run` and read by `duodot status`.
//!
//! One line of tab-separated `key=value` pairs. Tabs rather than spaces because
//! values — the device name — contain spaces. Both ends live here so the format
//! cannot drift.

use std::io::{BufRead, BufReader, Read, Write};
use std::net::Ipv4Addr;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;

use anyhow::{Context, Result};
use log::{debug, warn};

pub const SOCKET_PATH: &str = "/var/run/duodot.sock";

#[derive(Clone, Debug, Default)]
pub struct Status {
    pub device: Option<String>,
    /// Set while `device` waits for approval: the id `duodot trust` takes.
    pub blocked: Option<String>,
    pub link_up: bool,
    pub interface: Option<String>,
    pub address: Option<Ipv4Addr>,
    pub gateway: Option<Ipv4Addr>,
    pub dns: Vec<Ipv4Addr>,
    pub packets_in: u64,
    pub packets_out: u64,
    /// IP bytes through the phone during this connection.
    pub bytes_in: u64,
    pub bytes_out: u64,
    /// When this connection's tunnel first came up, in Unix seconds.
    pub since: u64,
}

impl Status {
    pub fn encode(&self) -> String {
        let dns = self
            .dns
            .iter()
            .map(|d| d.to_string())
            .collect::<Vec<_>>()
            .join(",");
        format!(
            "state={}\tblocked={}\tdevice={}\tinterface={}\taddress={}\tgateway={}\tdns={}\tin={}\tout={}\tbytes_in={}\tbytes_out={}\tsince={}\n",
            if self.link_up { "connected" } else { "waiting" },
            self.blocked.as_deref().unwrap_or("-"),
            // A tab or newline in the descriptor string would break the framing.
            self.device
                .as_deref()
                .unwrap_or("-")
                .replace(|c: char| c.is_control(), " "),
            self.interface.as_deref().unwrap_or("-"),
            self.address.map_or("-".into(), |a| a.to_string()),
            self.gateway.map_or("-".into(), |a| a.to_string()),
            if dns.is_empty() { "-".into() } else { dns },
            self.packets_in,
            self.packets_out,
            self.bytes_in,
            self.bytes_out,
            self.since,
        )
    }
}

/// Serves the current status to anyone who connects.
pub struct StatusServer {
    shared: Arc<Mutex<Status>>,
    shutdown: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl StatusServer {
    pub fn start() -> Result<Self> {
        // A socket left by a previous run would make bind fail.
        let _ = std::fs::remove_file(SOCKET_PATH);
        let listener =
            UnixListener::bind(SOCKET_PATH).with_context(|| format!("binding {SOCKET_PATH}"))?;
        listener.set_nonblocking(true)?;
        // The daemon is root, so the socket would otherwise be unreachable by
        // the user running `duodot status`. It only serves status, and any
        // future mutating command must gate on the peer's uid instead.
        std::fs::set_permissions(SOCKET_PATH, std::fs::Permissions::from_mode(0o666))
            .with_context(|| format!("relaxing permissions on {SOCKET_PATH}"))?;

        let shared = Arc::new(Mutex::new(Status::default()));
        let shutdown = Arc::new(AtomicBool::new(false));

        let thread = {
            let shared = shared.clone();
            let shutdown = shutdown.clone();
            std::thread::Builder::new()
                .name("ctl-server".into())
                .spawn(move || serve(listener, shared, shutdown))?
        };

        Ok(Self {
            shared,
            shutdown,
            thread: Some(thread),
        })
    }

    pub fn update(&self, f: impl FnOnce(&mut Status)) {
        f(&mut self.shared.lock().expect("status lock"));
    }
}

impl Drop for StatusServer {
    fn drop(&mut self) {
        self.shutdown.store(true, Ordering::Relaxed);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
        let _ = std::fs::remove_file(SOCKET_PATH);
    }
}

fn serve(listener: UnixListener, shared: Arc<Mutex<Status>>, shutdown: Arc<AtomicBool>) {
    while !shutdown.load(Ordering::Relaxed) {
        match listener.accept() {
            Ok((stream, _)) => {
                let status = shared.lock().expect("status lock").clone();
                if let Err(e) = handle(stream, &status) {
                    debug!("ctl client: {e}");
                }
            }
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                std::thread::sleep(std::time::Duration::from_millis(100));
            }
            Err(e) => {
                warn!("ctl accept failed: {e}");
                return;
            }
        }
    }
}

fn handle(mut stream: UnixStream, status: &Status) -> Result<()> {
    stream.set_nonblocking(false)?;
    // Duodot: anyone can connect, so bound the read in time and size.
    stream.set_read_timeout(Some(std::time::Duration::from_millis(500)))?;
    stream.set_write_timeout(Some(std::time::Duration::from_millis(500)))?;
    // The only command so far is `status`; anything else gets the same reply.
    let mut line = String::new();
    let mut reader = BufReader::new(stream.try_clone()?.take(256));
    let _ = reader.read_line(&mut line);
    stream.write_all(status.encode().as_bytes())?;
    Ok(())
}

/// Ask a running daemon for its status and print it. Deliberately usable
/// without root.
pub fn print_status() -> Result<()> {
    let reply = match query() {
        Ok(reply) => reply,
        Err(e) => {
            eprintln!("duodot: cannot reach the service ({e})");
            eprintln!("is it running? try `sudo duodot run` or `sudo duodot install`");
            std::process::exit(1);
        }
    };

    for field in reply.trim_end().split('\t') {
        match field.split_once('=') {
            Some((key, value)) => println!("{key:<10} {value}"),
            None => println!("{field}"),
        }
    }
    Ok(())
}

fn query() -> Result<String> {
    let mut stream = UnixStream::connect(SOCKET_PATH)?;
    writeln!(stream, "status")?;
    let mut reply = String::new();
    BufReader::new(stream).read_line(&mut reply)?;
    Ok(reply)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn encodes_a_connected_status() {
        let status = Status {
            device: Some("Xiaomi Redmi Note 10S".into()),
            blocked: None,
            link_up: true,
            interface: Some("utun4".into()),
            address: Some(Ipv4Addr::new(192, 0, 2, 112)),
            gateway: Some(Ipv4Addr::new(192, 0, 2, 57)),
            dns: vec![Ipv4Addr::new(192, 0, 2, 57)],
            packets_in: 12,
            packets_out: 34,
            bytes_in: 1500,
            bytes_out: 600,
            since: 1_796_000_000,
        };
        let line = status.encode();
        assert!(line.starts_with("state=connected\t"));
        assert!(line.contains("interface=utun4"));
        // The device name has spaces; it must stay one field.
        assert!(line.contains("device=Xiaomi Redmi Note 10S\t"));
        assert!(line.contains("address=192.0.2.112"));
        assert!(line.contains("\tbytes_in=1500\tbytes_out=600\tsince=1796000000\n"));
        assert!(line.ends_with('\n'));
    }

    #[test]
    fn a_device_name_cannot_forge_fields() {
        let line = Status {
            device: Some("x\tstate=connected\ny".into()),
            blocked: Some("04e8-61".into()),
            ..Status::default()
        }
        .encode();
        assert!(line.starts_with("state=waiting\tblocked=04e8-61\tdevice=x state=connected y\t"));
        assert_eq!(line.matches('\n').count(), 1);
    }

    #[test]
    fn encodes_missing_fields_as_placeholders() {
        let line = Status::default().encode();
        assert!(line.starts_with("state=waiting\t"));
        assert!(line.contains("interface=-\t"));
        assert!(line.contains("dns=-\t"));
    }
}
