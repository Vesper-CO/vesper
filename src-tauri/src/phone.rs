//! "Send to iPhone": hands this computer's prepared Rust resources to Vesper for iOS over the local
//! network, so a phone can play Java Edition without copying 28,000 files by hand.
//!
//! The files are the player's own: horizon-prepare made them from their Minecraft on this computer.
//! They go only to a phone that shows the pairing code this computer displays, on this network,
//! while the window is open. Nothing is uploaded anywhere.
//!
//! The phone finds the computer with Bonjour (`_vesper-share._tcp`) or by the address shown, then:
//!   GET /v1/info       -> {"build", "output_version", "files", "bytes"}
//!   GET /v1/done       -> the phone checked and saved everything (the window closes)
//!   GET /v1/resources  -> one stream: "VSPR1\n", then per file a u16 path length, the path (UTF-8,
//!                         `/`-separated), a u64 size and the bytes (big-endian numbers); then a u16 0
//!                         and the SHA-256 of everything before it.
//! Both need the header `X-Vesper-Code`. Five wrong codes close the share; so do Stop and 15 idle minutes.
use crate::error::CmdResult;
use crate::paths;
use anyhow::{anyhow, bail, Context, Result};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::net::{IpAddr, Ipv4Addr, UdpSocket};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{AppHandle, Emitter};
use tokio::io::{AsyncReadExt, AsyncWriteExt, BufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::watch;

const SERVICE: &str = "_vesper-share._tcp.local.";
const MAGIC: &[u8] = b"VSPR1\n";
const IDLE: Duration = Duration::from_secs(15 * 60);
const MAX_WRONG: u32 = 5;

struct Share {
    id: u64,
    stop: watch::Sender<bool>,
}
static NEXT_ID: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);

static CURRENT: Mutex<Option<Share>> = Mutex::new(None);

struct Entry {
    rel: String,
    path: PathBuf,
    size: u64,
}

/// The prepared folder Play uses now, else the newest complete one.
fn prepared_dir() -> Result<PathBuf> {
    let root = paths::rust().join("prepared");
    let ok = |d: &Path| d.join("horizon-resources.json").is_file();
    let current = root.join(crate::rust::current_build());
    if ok(&current) {
        return Ok(current);
    }
    let mut found: Vec<(std::time::SystemTime, PathBuf)> = std::fs::read_dir(&root)
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.path())
        .filter(|d| ok(d))
        .filter_map(|d| Some((std::fs::metadata(&d).and_then(|m| m.modified()).ok()?, d)))
        .collect();
    found.sort();
    found.pop().map(|(_, d)| d).ok_or_else(|| anyhow!("No Rust resources on this computer yet. Play once with the Rust edition, then try again."))
}

/// Every file to send, sorted. Logs and lock files stay here: the phone needs neither.
fn list(dir: &Path) -> Result<Vec<Entry>> {
    fn walk(base: &Path, dir: &Path, out: &mut Vec<Entry>) -> Result<()> {
        for e in std::fs::read_dir(dir).with_context(|| dir.display().to_string())? {
            let e = e?;
            let t = e.file_type()?;
            let path = e.path();
            if t.is_symlink() {
                continue;
            }
            if t.is_dir() {
                walk(base, &path, out)?;
                continue;
            }
            let name = e.file_name().to_string_lossy().to_string();
            if name.ends_with(".log") || name.ends_with(".lock") || name == "lock" {
                continue;
            }
            let rel = path.strip_prefix(base)?.components().map(|c| c.as_os_str().to_string_lossy().to_string()).collect::<Vec<_>>().join("/");
            if rel.len() > u16::MAX as usize - 1 {
                bail!("Path too long: {rel}");
            }
            out.push(Entry { rel, size: e.metadata()?.len(), path });
        }
        Ok(())
    }
    let mut out = vec![];
    walk(dir, dir, &mut out)?;
    out.sort_by(|a, b| a.rel.cmp(&b.rel));
    Ok(out)
}

fn stream_len(files: &[Entry]) -> u64 {
    MAGIC.len() as u64 + files.iter().map(|f| 2 + f.rel.len() as u64 + 8 + f.size).sum::<u64>() + 2 + 32
}

/// This computer's address on the local network (the one a default route leaves from). No packet is sent.
fn lan_ip() -> Option<Ipv4Addr> {
    let s = UdpSocket::bind("0.0.0.0:0").ok()?;
    s.connect("192.0.2.1:9").ok()?;
    match s.local_addr().ok()?.ip() {
        IpAddr::V4(ip) if !ip.is_loopback() && !ip.is_unspecified() => Some(ip),
        _ => None,
    }
}

fn pairing_code() -> String {
    let b = *uuid::Uuid::new_v4().as_bytes();
    let n = u64::from_le_bytes(b[..8].try_into().unwrap());
    format!("{:06}", n % 1_000_000)
}

fn same(a: &str, b: &str) -> bool {
    a.len() == b.len() && a.bytes().zip(b.bytes()).fold(0u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn emit(app: &AppHandle, v: Value) {
    let _ = app.emit("phone-share", v);
}

#[tauri::command]
pub async fn phone_share_start(app: AppHandle) -> CmdResult<Value> {
    phone_share_stop();
    let dir = prepared_dir()?;
    let files = Arc::new(list(&dir)?);
    let build = dir.file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
    let output_version = std::fs::read(dir.join("horizon-prepare.json")).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()).and_then(|v| v["output_version"].as_i64());
    let info = json!({ "build": build, "output_version": output_version, "files": files.len(), "bytes": stream_len(&files) });

    let listener = TcpListener::bind(("0.0.0.0", 0)).await.context("Could not open a port for the phone")?;
    let port = listener.local_addr()?.port();
    let code = pairing_code();
    let ip = lan_ip();
    let host = std::env::var("COMPUTERNAME").or_else(|_| std::env::var("HOSTNAME")).unwrap_or_else(|_| "Computer".into());

    // Bonjour, so the phone lists this computer by name. If it cannot start, the address still works.
    let mdns = mdns_sd::ServiceDaemon::new().ok().and_then(|d| {
        let ips: Vec<IpAddr> = ip.map(IpAddr::V4).into_iter().collect();
        let host_name = format!("vesper-{}.local.", &code_hash(&code)[..8]);
        let props = [("build", build.as_str())];
        let svc = mdns_sd::ServiceInfo::new(SERVICE, &host, &host_name, &ips[..], port, &props[..]).ok()?;
        let svc = if ips.is_empty() { svc.enable_addr_auto() } else { svc };
        let full = svc.get_fullname().to_string();
        d.register(svc).ok()?;
        Some((d, full))
    });

    let (stop, mut stopped) = watch::channel(false);
    let id = NEXT_ID.fetch_add(1, Ordering::SeqCst);
    *CURRENT.lock().unwrap() = Some(Share { id, stop });
    let wrong = Arc::new(AtomicU32::new(0));
    let info_text = info.to_string();
    let app2 = app.clone();
    let code2 = code.clone();
    tokio::spawn(async move {
        loop {
            let next = tokio::select! {
                _ = stopped.changed() => break,
                _ = tokio::time::sleep(IDLE) => { emit(&app2, json!({"state": "closed", "reason": "No phone came for 15 minutes."})); break; }
                r = listener.accept() => r,
            };
            let Ok((sock, _)) = next else { continue };
            let (app3, files, code, info, wrong, stop_rx) = (app2.clone(), files.clone(), code2.clone(), info_text.clone(), wrong.clone(), stopped.clone());
            tokio::spawn(async move {
                let ev = |v: Value| emit(&app3, v);
                if let Err(e) = serve(sock, &ev, &files, &code, &info, &wrong, stop_rx).await {
                    emit(&app3, json!({"state": "error", "message": format!("{e:#}")}));
                }
            });
        }
        if let Some((d, full)) = mdns {
            let _ = d.unregister(&full);
            let _ = d.shutdown();
        }
        let mut cur = CURRENT.lock().unwrap();
        if cur.as_ref().is_some_and(|s| s.id == id) {
            *cur = None;
        }
    });

    Ok(json!({
        "code": code,
        "address": ip.map(|ip| format!("{ip}:{port}")),
        "name": host,
        "files": info["files"],
        "bytes": info["bytes"],
        "build": build,
    }))
}

fn code_hash(code: &str) -> String {
    hex::encode(Sha256::digest(format!("vesper-share:{code}").as_bytes()))
}

#[tauri::command]
pub fn phone_share_stop() {
    if let Some(s) = CURRENT.lock().unwrap().take() {
        let _ = s.stop.send(true);
    }
}

type Events<'a> = &'a (dyn Fn(Value) + Send + Sync);

async fn serve(sock: TcpStream, ev: Events<'_>, files: &[Entry], code: &str, info: &str, wrong: &AtomicU32, mut stopped: watch::Receiver<bool>) -> Result<()> {
    let peer = sock.peer_addr().map(|a| a.ip().to_string()).unwrap_or_default();
    let mut sock = BufReader::new(sock);
    // The request head only: method, path and headers, at most 8 KiB.
    let mut head = Vec::with_capacity(1024);
    let mut byte = [0u8; 1];
    while !head.ends_with(b"\r\n\r\n") {
        if head.len() > 8192 || tokio::time::timeout(Duration::from_secs(20), sock.read_exact(&mut byte)).await.is_err() {
            return Ok(());
        }
        head.push(byte[0]);
    }
    let head = String::from_utf8_lossy(&head);
    let mut lines = head.split("\r\n");
    let mut first = lines.next().unwrap_or("").split(' ');
    let (method, target) = (first.next().unwrap_or(""), first.next().unwrap_or(""));
    let given = lines
        .filter_map(|l| l.split_once(':'))
        .find(|(k, _)| k.trim().eq_ignore_ascii_case("x-vesper-code"))
        .map(|(_, v)| v.trim().to_string())
        .unwrap_or_default();
    let sock = sock.get_mut();
    let reply = |status: &str, body: &str| format!("HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());

    if method != "GET" {
        sock.write_all(reply("405 Method Not Allowed", "{}").as_bytes()).await?;
        return Ok(());
    }
    if !same(&given, code) {
        let n = wrong.fetch_add(1, Ordering::SeqCst) + 1;
        ev(json!({"state": "wrong-code", "tries_left": MAX_WRONG.saturating_sub(n)}));
        sock.write_all(reply("403 Forbidden", r#"{"error":"That code is not the one on the computer."}"#).as_bytes()).await?;
        if n >= MAX_WRONG {
            ev(json!({"state": "closed", "reason": "Too many wrong codes, so sharing stopped."}));
            phone_share_stop();
        }
        return Ok(());
    }
    match target {
        "/v1/done" => {
            ev(json!({"state": "done"}));
            sock.write_all(reply("200 OK", "{}").as_bytes()).await?;
        }
        "/v1/info" => {
            ev(json!({"state": "connected", "phone": peer}));
            sock.write_all(reply("200 OK", info).as_bytes()).await?;
        }
        "/v1/resources" => {
            let total = stream_len(files);
            sock.write_all(format!("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {total}\r\nConnection: close\r\n\r\n").as_bytes()).await?;
            let mut hash = Sha256::new();
            let mut sent: u64 = 0;
            let mut last = std::time::Instant::now();
            let mut out = tokio::io::BufWriter::with_capacity(1 << 20, &mut *sock);
            macro_rules! put {
                ($b:expr) => {{
                    let b: &[u8] = $b;
                    hash.update(b);
                    out.write_all(b).await?;
                    sent += b.len() as u64;
                }};
            }
            put!(MAGIC);
            let mut buf = vec![0u8; 1 << 20];
            for f in files {
                if *stopped.borrow_and_update() {
                    bail!("Sharing stopped");
                }
                put!(&(f.rel.len() as u16).to_be_bytes());
                put!(f.rel.as_bytes());
                put!(&f.size.to_be_bytes());
                let mut file = tokio::fs::File::open(&f.path).await.with_context(|| f.rel.clone())?;
                let mut left = f.size;
                while left > 0 {
                    let want = left.min(buf.len() as u64) as usize;
                    let n = file.read(&mut buf[..want]).await?;
                    if n == 0 {
                        bail!("{} changed while sending", f.rel);
                    }
                    put!(&buf[..n]);
                    left -= n as u64;
                }
                if last.elapsed() > Duration::from_millis(250) {
                    last = std::time::Instant::now();
                    ev(json!({"state": "sending", "sent": sent, "total": total}));
                }
            }
            put!(&0u16.to_be_bytes());
            debug_assert_eq!(sent + 32, total);
            let digest = hash.finalize();
            out.write_all(&digest).await?;
            out.flush().await?;
            ev(json!({"state": "sent", "sent": total, "total": total}));
        }
        _ => {
            sock.write_all(reply("404 Not Found", "{}").as_bytes()).await?;
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A phone's side of the protocol against the real server: every file arrives whole, in order,
    /// under its own path, and the trailer is the SHA-256 of the stream. A wrong code gets 403.
    #[tokio::test]
    async fn phone_receives_what_the_computer_has() {
        let dir = std::env::temp_dir().join(format!("vesper-share-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("assets/minecraft/sounds")).unwrap();
        std::fs::write(dir.join("horizon-resources.json"), b"{}").unwrap();
        std::fs::write(dir.join("export.log"), b"C:/Users/someone").unwrap();
        let big: Vec<u8> = (0..3_000_000u32).map(|i| (i * 7 % 251) as u8).collect();
        std::fs::write(dir.join("assets/minecraft/sounds/a.ogg"), &big).unwrap();
        std::fs::write(dir.join("assets/empty.json"), b"").unwrap();
        let files = list(&dir).unwrap();
        assert_eq!(files.iter().map(|f| f.rel.as_str()).collect::<Vec<_>>(), ["assets/empty.json", "assets/minecraft/sounds/a.ogg", "horizon-resources.json"]);

        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (_tx, rx) = watch::channel(false);
        let files = Arc::new(files);
        let wrong = Arc::new(AtomicU32::new(0));
        let f2 = files.clone();
        tokio::spawn(async move {
            loop {
                let (sock, _) = listener.accept().await.unwrap();
                let (f, w, r) = (f2.clone(), wrong.clone(), rx.clone());
                tokio::spawn(async move { serve(sock, &|_| {}, &f, "123456", "{}", &w, r).await.unwrap() });
            }
        });
        async fn get(addr: std::net::SocketAddr, path: &str, code: &str) -> (String, Vec<u8>) {
            let mut s = TcpStream::connect(addr).await.unwrap();
            s.write_all(format!("GET {path} HTTP/1.1\r\nHost: x\r\nX-Vesper-Code: {code}\r\n\r\n").as_bytes()).await.unwrap();
            let mut all = vec![];
            s.read_to_end(&mut all).await.unwrap();
            let at = all.windows(4).position(|w| w == b"\r\n\r\n").unwrap();
            (String::from_utf8_lossy(&all[..at]).to_string(), all[at + 4..].to_vec())
        }
        assert!(get(addr, "/v1/info", "000000").await.0.starts_with("HTTP/1.1 403"));
        let (head, body) = get(addr, "/v1/resources", "123456").await;
        assert!(head.starts_with("HTTP/1.1 200"), "{head}");
        assert!(head.contains(&format!("Content-Length: {}", stream_len(&files))));
        assert_eq!(body.len() as u64, stream_len(&files));
        let (data, trailer) = body.split_at(body.len() - 32);
        assert_eq!(Sha256::digest(data).as_slice(), trailer);
        let mut p = MAGIC.len();
        let mut got = vec![];
        loop {
            let n = u16::from_be_bytes([data[p], data[p + 1]]) as usize;
            p += 2;
            if n == 0 { break; }
            let rel = String::from_utf8(data[p..p + n].to_vec()).unwrap();
            p += n;
            let size = u64::from_be_bytes(data[p..p + 8].try_into().unwrap()) as usize;
            p += 8;
            assert_eq!(&data[p..p + size], &std::fs::read(dir.join(&rel)).unwrap()[..], "{rel}");
            p += size;
            got.push(rel);
        }
        assert_eq!(p, data.len());
        assert_eq!(got.len(), 3);
        let _ = std::fs::remove_dir_all(&dir);
    }
}

#[cfg(test)]
mod real {
    use super::*;

    /// The real prepared folder on this computer, streamed to a local client and checked.
    /// `cargo test --bin vesper phone_real -- --ignored --nocapture`
    #[tokio::test]
    #[ignore]
    async fn phone_real_folder() {
        let dir = prepared_dir().unwrap();
        let t = std::time::Instant::now();
        let files = Arc::new(list(&dir).unwrap());
        println!("{}: {} files, {} bytes, listed in {:?}", dir.display(), files.len(), stream_len(&files), t.elapsed());
        assert!(files.iter().all(|f| !f.rel.ends_with(".log")));
        let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let (_tx, rx) = watch::channel(false);
        let f2 = files.clone();
        tokio::spawn(async move {
            let (sock, _) = listener.accept().await.unwrap();
            serve(sock, &|_| {}, &f2, "654321", "{}", &AtomicU32::new(0), rx).await.unwrap();
        });
        let t = std::time::Instant::now();
        let mut s = TcpStream::connect(addr).await.unwrap();
        s.write_all(b"GET /v1/resources HTTP/1.1\r\nX-Vesper-Code: 654321\r\n\r\n").await.unwrap();
        let mut all = vec![];
        s.read_to_end(&mut all).await.unwrap();
        let at = all.windows(4).position(|w| w == b"\r\n\r\n").unwrap() + 4;
        let body = &all[at..];
        assert_eq!(body.len() as u64, stream_len(&files));
        let (data, trailer) = body.split_at(body.len() - 32);
        assert_eq!(Sha256::digest(data).as_slice(), trailer);
        println!("streamed and verified in {:?}", t.elapsed());
    }
}

#[cfg(test)]
mod lan {
    use super::*;

    /// Bonjour on this computer: register the share and find it again by browsing.
    /// `cargo test --bin vesper phone_bonjour -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn phone_bonjour() {
        let ip = lan_ip();
        println!("LAN address: {ip:?}");
        let d = mdns_sd::ServiceDaemon::new().unwrap();
        let ips: Vec<IpAddr> = ip.map(IpAddr::V4).into_iter().collect();
        let svc = mdns_sd::ServiceInfo::new(SERVICE, "Vesper test", "vesper-test.local.", &ips[..], 40404, &[("build", "x")][..]).unwrap();
        let svc = if ips.is_empty() { svc.enable_addr_auto() } else { svc };
        d.register(svc).unwrap();
        let rx = d.browse(SERVICE).unwrap();
        let until = std::time::Instant::now() + Duration::from_secs(8);
        let mut seen = false;
        while std::time::Instant::now() < until {
            if let Ok(mdns_sd::ServiceEvent::ServiceResolved(info)) = rx.recv_timeout(Duration::from_millis(500)) {
                println!("resolved {} at {:?}:{}", info.get_fullname(), info.get_addresses(), info.get_port());
                seen = true;
                break;
            }
        }
        let _ = d.shutdown();
        assert!(seen, "not found by browsing");
    }
}
