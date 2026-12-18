//! Updating in place: the release's latest.json names this app's new exe and its signature (made with the same key
//! as the launcher's other updates). The new exe is downloaded, checked against the key in src-tauri/tauri.conf.json,
//! put where the running one is (which Windows lets you rename while it runs), and started.

use base64::Engine;
use futures_util::StreamExt;
use serde_json::Value;
use std::path::PathBuf;

pub const LATEST: &str = "https://github.com/Vesper-CO/vesper/releases/latest/download/latest.json";
/// This app's entry in latest.json (the launcher's own updater only reads its own platform names).
pub const PLATFORM: &str = "native-windows-x86_64";

pub async fn latest() -> Result<Value, String> {
    reqwest::get(LATEST).await.map_err(|e| e.to_string())?.error_for_status().map_err(|e| e.to_string())?.json().await.map_err(|e| e.to_string())
}

/// The new exe's address and signature, when the release has one for this app.
pub fn entry(latest: &Value) -> Option<(String, String)> {
    let p = &latest["platforms"][PLATFORM];
    Some((p["url"].as_str()?.to_string(), p["signature"].as_str()?.to_string()))
}

/// The updater's public key from tauri.conf.json (a minisign key, base64 of its text file).
fn public_key() -> Result<minisign_verify::PublicKey, String> {
    let conf: Value = serde_json::from_str(include_str!("../../src-tauri/tauri.conf.json")).map_err(|e| e.to_string())?;
    let b64 = conf["plugins"]["updater"]["pubkey"].as_str().ok_or("This build has no update key")?;
    let text = String::from_utf8(base64::engine::general_purpose::STANDARD.decode(b64.trim()).map_err(|e| e.to_string())?).map_err(|e| e.to_string())?;
    minisign_verify::PublicKey::decode(&text).map_err(|_| "This build's update key is unreadable".to_string())
}

/// Whether `data` was signed with the release key (`sig`: base64 of the minisign signature file, as `tauri signer` writes it).
pub fn verify(data: &[u8], sig: &str) -> Result<(), String> {
    let text = String::from_utf8(base64::engine::general_purpose::STANDARD.decode(sig.trim()).map_err(|_| "The update's signature is unreadable")?).map_err(|_| "The update's signature is unreadable")?;
    let sig = minisign_verify::Signature::decode(&text).map_err(|_| "The update's signature is unreadable")?;
    public_key()?.verify(data, &sig, true).map_err(|_| "The update's signature does not match, so it was not installed.".to_string())
}

/// Downloads and checks the new exe, then swaps it in for the running one; returns the path to start.
/// `progress(done, total)` is called as it downloads.
pub async fn install(url: &str, sig: &str, progress: impl Fn(u64, u64)) -> Result<PathBuf, String> {
    let r = reqwest::get(url).await.map_err(|e| e.to_string())?.error_for_status().map_err(|e| e.to_string())?;
    let total = r.content_length().unwrap_or(0);
    let mut data = Vec::with_capacity(total as usize);
    let mut stream = r.bytes_stream();
    let mut last = 0u64;
    while let Some(chunk) = stream.next().await {
        data.extend_from_slice(&chunk.map_err(|e| e.to_string())?);
        let n = data.len() as u64;
        if n - last > 256 * 1024 || n == total { progress(n, total.max(n)); last = n; }
    }
    if data.len() < 1024 || &data[..2] != b"MZ" { return Err("The download is not a Windows program".into()); }
    verify(&data, sig)?;
    let exe = std::env::current_exe().map_err(|e| e.to_string())?;
    let (new, old) = (exe.with_extension("new.exe"), exe.with_extension("old.exe"));
    let fail = |e: std::io::Error| format!("Could not replace Vesper in {}: {e}. Move it to a folder you can write to, or download the new version from playvesper.xyz.", exe.parent().map(|p| p.display().to_string()).unwrap_or_default());
    std::fs::write(&new, &data).map_err(fail)?;
    let _ = std::fs::remove_file(&old);
    std::fs::rename(&exe, &old).map_err(fail)?;
    if let Err(e) = std::fs::rename(&new, &exe) {
        let _ = std::fs::rename(&old, &exe); // put the running one back
        return Err(fail(e));
    }
    Ok(exe)
}

/// Removes the previous exe left by an update (it was still running when it was replaced).
pub fn clean_up() {
    if let Ok(exe) = std::env::current_exe() { let _ = std::fs::remove_file(exe.with_extension("old.exe")); }
}
