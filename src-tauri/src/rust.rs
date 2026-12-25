//! "Rust" instances: Minecraft rewritten in Rust (the open-source Horizon project, MIT license,
//! github.com/horizon-rust/horizon), run instead of Java.
//!
//! Vesper does not bundle Horizon or any Minecraft file. On first Play it:
//!  1. downloads Vesper's rebranded build (or, until one exists, Horizon's official `nightly`) and checks its Ed25519-signed SHA-256,
//!  2. fetches the player's own Minecraft files from Mojang (only for a signed-in owner),
//!  3. runs `horizon-prepare`, which builds the game's resources from those files,
//!  4. starts `horizon-client`, handing over the Microsoft session on stdin (Horizon's Launch API).
use crate::{auth::Session, download::*, instances::{self, now, Instance}, launch::{self, Running}, mojang, paths};
use anyhow::{anyhow, bail, Context, Result};
use base64::{engine::general_purpose::STANDARD as B64, Engine};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{path::{Path, PathBuf}, process::Stdio};
use tauri::{AppHandle, Emitter};
use tokio::{io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader}, process::Command};

/// The Minecraft version Horizon is built for. Updated from the build itself on first Play.
pub const MC_VERSION: &str = "26.4.1";

/// Vesper's own build of the Rust client (rebranded; made by the `vesper-rust` repository's workflow).
const VESPER_BASE: &str = "https://github.com/Vesper-CO/vesper-rust/releases/latest/download";
const VESPER_ARCHIVE: &str = "vesper-rust-windows-x64.zip";
/// Raw Ed25519 public key, BASE64 (32 bytes -> 44 characters ending in `=`), one line, no colons or spaces.
/// while it is empty, Vesper only uses the official Horizon build below.
const VESPER_KEY: &str = "3Hjopxi2FoT1ipLAAfNoN91ZGKY3uRrpicNU3YEUwPs=";
/// The official Horizon build, used where no Vesper build exists: the GitHub release tagged `nightly`. Its API answer
/// names the build (`Nightly <date> · <commit>`), which its per-build signature signs.
const HORIZON_BASE: &str = "https://github.com/horizon-rust/horizon/releases/download/nightly";
const API_RELEASE: &str = "https://api.github.com/repos/horizon-rust/horizon/releases/tags/nightly";
/// Fallbacks, in order, while GitHub cannot be reached: the GitLab release Horizon kept during its time there (its
/// API answer lists where each file is), and Horizon's own download server, which carries the same signed Nightly
/// for every system. Each one's SHA256SUMS must carry Horizon's signature all the same.
const GITLAB_BASE: &str = "https://gitlab.com/horizon-rust/horizon/-/releases/nightly/downloads";
const GITLAB_API: &str = "https://gitlab.com/api/v4/projects/horizon-rust%2Fhorizon/releases/nightly";
const HORIZON_MIRROR: &str = "https://dl.playhorizon.dev/nightly";
/// Horizon's release-signing keys (crates/horizon-release-sign/release-keys.txt in its repository): the one
/// GitHub's release job held, and the one made for GitLab's release job on 2026-12-06.
const HORIZON_KEYS: [&str; 2] = ["MU4oiIQcCxkZvbwSjjXs7SySCuM6ywRQ3nGaJYZG0gw=", "m++JJAsVOqwwVfOArWR4yvwctB7mxJbeapvFs2ZcUfw="];
/// How often Play looks for a newer Vesper build (two tiny files; the zip is only downloaded when it changed).
const RECHECK_SECS: u64 = 10 * 60;

struct Source {
    base: &'static str,
    archive: &'static str,
    vesper: bool,
    /// A GitLab release's API answer, which lists its files and names the build (for its own signature).
    api: Option<&'static str>,
}
/// Vesper's own build exists for Windows x64 only; elsewhere the official Horizon build is used.
const VESPER_BUILD: bool = cfg!(all(windows, target_arch = "x86_64")) && !VESPER_KEY.is_empty();

/// Horizon's Nightly archive for this computer (its release_assets.rs names them).
const HORIZON_ARCHIVE: &str = if cfg!(target_os = "linux") {
    "horizon-linux-x86_64.tar.gz"
} else if cfg!(target_os = "macos") {
    if cfg!(target_arch = "aarch64") { "horizon-macos-arm64.zip" } else { "horizon-macos-x64.zip" }
} else if cfg!(target_arch = "aarch64") {
    "horizon-windows-arm64.zip"
} else {
    "horizon-windows-x64.zip"
};

fn sources() -> Vec<Source> {
    let mut v = vec![];
    if VESPER_BUILD {
        v.push(Source { base: VESPER_BASE, archive: VESPER_ARCHIVE, vesper: true, api: None });
    }
    v.push(Source { base: HORIZON_BASE, archive: HORIZON_ARCHIVE, vesper: false, api: Some(API_RELEASE) });
    v.push(Source { base: GITLAB_BASE, archive: HORIZON_ARCHIVE, vesper: false, api: Some(GITLAB_API) });
    v.push(Source { base: HORIZON_MIRROR, archive: HORIZON_ARCHIVE, vesper: false, api: None });
    v
}

#[derive(Serialize, Deserialize, Default)]
struct State {
    build: String,
    checked: u64,
    /// True when the installed build is Vesper's own (not the Horizon fallback).
    #[serde(default)]
    vesper: bool,
}
fn state_path() -> PathBuf { paths::rust().join("state.json") }
/// The build Play uses now (its prepared resources are `prepared/<build>`).
pub fn current_build() -> String { load_state().build }
fn load_state() -> State {
    std::fs::read(state_path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}
fn save_state(s: &State) {
    let _ = std::fs::create_dir_all(paths::rust());
    if let Ok(b) = serde_json::to_vec_pretty(s) {
        let _ = std::fs::write(state_path(), b);
    }
}

pub struct Build {
    pub id: String,
    pub dir: PathBuf,
}
fn build_dir(id: &str) -> PathBuf { paths::rust().join("builds").join(id) }
/// A program of the build: `<name>.exe` on Windows, `<name>` elsewhere. It is normally at the top of the build;
/// a macOS or Linux archive may keep it a few folders down (an app bundle's `Contents/MacOS`), so look there too.
fn program(dir: &Path, name: &str) -> Option<PathBuf> {
    let file = if cfg!(windows) { format!("{name}.exe") } else { name.to_string() };
    let top = dir.join(&file);
    if top.is_file() {
        return Some(top);
    }
    fn find(dir: &Path, file: &str, depth: u32) -> Option<PathBuf> {
        let rd = std::fs::read_dir(dir).ok()?;
        let mut sub = vec![];
        for e in rd.flatten() {
            let p = e.path();
            if p.is_dir() {
                sub.push(p);
            } else if e.file_name().to_string_lossy() == file {
                return Some(p);
            }
        }
        (depth > 0).then(|| sub.iter().find_map(|d| find(d, file, depth - 1))).flatten()
    }
    find(dir, &file, 4)
}
/// Vesper's build names its program vesper-client; the official one is horizon-client.
fn client_exe(dir: &Path) -> PathBuf {
    program(dir, "vesper-client")
        .or_else(|| program(dir, "horizon-client"))
        .unwrap_or_else(|| dir.join(if cfg!(windows) { "horizon-client.exe" } else { "horizon-client" }))
}
fn prepare_exe(dir: &Path) -> PathBuf {
    program(dir, "horizon-prepare").unwrap_or_else(|| dir.join(if cfg!(windows) { "horizon-prepare.exe" } else { "horizon-prepare" }))
}

/// The native mods compiled into the installed Vesper build, as the build workflow listed them in
/// `vesper-mods.json` beside the client (id, name, version, summary, icon). An older build has no
/// such file, so none.
pub fn builtin_mods() -> Vec<serde_json::Value> {
    let dir = build_dir(&load_state().build);
    std::fs::read(dir.join("vesper-mods.json"))
        .ok()
        .and_then(|b| serde_json::from_slice::<serde_json::Value>(&b).ok())
        .and_then(|v| v.get("mods").and_then(|m| m.as_array().cloned()))
        .unwrap_or_default()
}

/// Ids of those mods.
pub fn builtin_ids() -> Vec<String> {
    builtin_mods().iter().filter_map(|m| m.get("id").and_then(|i| i.as_str()).map(String::from)).collect()
}

const MODS_ASSET: &str = "vesper-mods.json";
fn latest_path() -> PathBuf { paths::rust().join("latest-mods.json") }

#[derive(Serialize, Deserialize, Default)]
struct LatestCache {
    checked: u64,
    mods: Vec<Value>,
}

/// The native mods in Vesper's newest published build, read from the small `vesper-mods.json` the build workflow
/// publishes beside the zip (its hash is in the signed SHA256SUMS). This lets the Mod Library tell the player which
/// mods an update brings without downloading the whole build. Cached for a few minutes; empty when unknown.
pub async fn latest_mods() -> Vec<Value> {
    let cached: Option<LatestCache> = std::fs::read(latest_path()).ok().and_then(|b| serde_json::from_slice(&b).ok());
    if let Some(c) = &cached {
        if now().saturating_sub(c.checked) < RECHECK_SECS {
            return c.mods.clone();
        }
    }
    match fetch_latest_mods().await {
        Ok(mods) => {
            let _ = std::fs::create_dir_all(paths::rust());
            if let Ok(b) = serde_json::to_vec(&LatestCache { checked: now(), mods: mods.clone() }) {
                let _ = std::fs::write(latest_path(), b);
            }
            mods
        }
        Err(_) => cached.map(|c| c.mods).unwrap_or_default(),
    }
}

async fn fetch_latest_mods() -> Result<Vec<Value>> {
    if !VESPER_BUILD {
        return Ok(vec![]);
    }
    let sums = http_bytes(&format!("{VESPER_BASE}/SHA256SUMS")).await?;
    let sig = http_bytes(&format!("{VESPER_BASE}/SHA256SUMS.sig")).await.ok().and_then(|b| String::from_utf8(b).ok());
    verify_vesper(&sums, sig.as_deref())?;
    let want = digest_for(&sums, MODS_ASSET)?; // a release from before this file existed has none: nothing is known
    let bytes = http_bytes(&format!("{VESPER_BASE}/{MODS_ASSET}")).await?;
    if hex::encode(Sha256::digest(&bytes)) != want {
        bail!("{MODS_ASSET} did not match the signed checksums");
    }
    let v: Value = serde_json::from_slice(&bytes)?;
    Ok(v.get("mods").and_then(|m| m.as_array().cloned()).unwrap_or_default())
}

/// Download Vesper's newest Rust build now (instead of on the next Play), so the Mod Library shows its native mods
/// as built in. Returns how many native mods the installed build has afterwards.
#[tauri::command]
pub async fn rust_update_build(app: AppHandle) -> crate::error::CmdResult<usize> {
    let (id, vesper) = fetch_latest(&app).await?;
    save_state(&State { build: id.clone(), checked: now(), vesper });
    prune(&id);
    let _ = std::fs::remove_file(latest_path());
    Ok(builtin_ids().len())
}

/// Whether the installed client shows its own Discord presence (singleplayer, multiplayer, dimension...).
/// The build workflow records it in `vesper-mods.json` (`"discord": true`) when it was built with
/// Vesper's Discord application id. Older builds have no such file, so no.
fn client_has_presence() -> bool {
    let dir = build_dir(&load_state().build);
    std::fs::read(dir.join("vesper-mods.json"))
        .ok()
        .and_then(|b| serde_json::from_slice::<serde_json::Value>(&b).ok())
        .and_then(|v| v.get("discord").and_then(|d| d.as_bool()))
        .unwrap_or(false)
}

/// The game shows its own Discord presence, so the launcher steps aside while it runs.
pub fn game_shows_presence() -> bool {
    crate::presence::available() && crate::settings::load().discord_presence && client_has_presence()
}

fn command(program: &Path) -> Command {
    let mut c = Command::new(program);
    // Vesper does not send anything to Horizon's servers: no "playing now" ping, no cosmetics
    // service. The client's own Discord presence runs only under Vesper's application, when the
    // build has one and the player has not turned it off in Vesper's settings.
    c.env("HORIZON_TELEMETRY_URL", "off").env("HORIZON_NO_HEARTBEAT", "1").env("HORIZON_COSMETICS", "0");
    if !game_shows_presence() {
        c.env("HORIZON_NO_DISCORD", "1");
    }
    // Set by the player, the switch is theirs.
    if cfg!(target_os = "macos") && std::env::var_os(MESH_SHADER_ENV).is_none() && mesh_terrain_drops_ground(&mac_chip()) {
        c.env(MESH_SHADER_ENV, "0");
    }
    #[cfg(windows)]
    c.creation_flags(0x0800_0000); // CREATE_NO_WINDOW
    c.kill_on_drop(true);
    c
}

/// Horizon's switch for drawing terrain with mesh shaders ("0": never), over its own Terrain Pipeline setting.
const MESH_SHADER_ENV: &str = "HORIZON_MESH_SHADER";

/// Whether this Mac's chip leaves the ground undrawn with mesh shaders. Metal starts at most 1024 mesh workgroups a
/// draw on M1 and M2 and drops the rest, so only water draws (horizon-rust/horizon#24141), yet Horizon's Auto times
/// mesh shaders as the fastest and picks them. Horizon turns them off on those chips itself from 690deaca8 on.
fn mesh_terrain_drops_ground(chip: &str) -> bool {
    let mut words = chip.split_whitespace();
    words.next() == Some("Apple") && matches!(words.next(), Some("M1" | "M2"))
}

/// The Mac's chip, such as "Apple M2 Pro"; empty on other systems.
fn mac_chip() -> String {
    if !cfg!(target_os = "macos") {
        return String::new();
    }
    std::process::Command::new("/usr/sbin/sysctl")
        .args(["-n", "machdep.cpu.brand_string"])
        .output()
        .map(|o| String::from_utf8_lossy(&o.stdout).trim().to_string())
        .unwrap_or_default()
}

fn stage(app: &AppHandle, id: &str, s: &str) {
    let _ = app.emit("launch-stage", json!({"id": id, "stage": s}));
}

// ---------- finding and verifying the build ----------

/// "Nightly 2026-10-28 · 0c02067" -> "nightly-2026-10-28-0c02067" (what the v2 signature covers).
fn title_version(title: &str) -> Option<String> {
    let (date, commit) = title.strip_prefix("Nightly ")?.split_once(" · ")?;
    let date_ok = date.len() == 10 && date.chars().enumerate().all(|(i, c)| if i == 4 || i == 7 { c == '-' } else { c.is_ascii_digit() });
    let commit_ok = (7..=40).contains(&commit.len()) && commit.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b));
    (date_ok && commit_ok).then(|| format!("nightly-{date}-{commit}"))
}

fn signed(key: &VerifyingKey, message: &str, sums: &[u8], signatures: &str) -> bool {
    let mut msg = message.as_bytes().to_vec();
    msg.extend_from_slice(sums);
    signatures
        .lines()
        .filter_map(|l| B64.decode(l.trim()).ok())
        .filter_map(|b| Signature::from_slice(&b).ok())
        .any(|s| key.verify(&msg, &s).is_ok())
}

fn key_from(b64: &str) -> Result<VerifyingKey> {
    let raw = B64.decode(b64)?;
    Ok(VerifyingKey::from_bytes(&raw.try_into().map_err(|_| anyhow!("Bad built-in release key"))?)?)
}

/// Vesper's own builds: one signature over a fixed channel line and the checksums.
fn verify_vesper(sums: &[u8], sig: Option<&str>) -> Result<()> {
    let key = key_from(VESPER_KEY)?;
    if let Some(sig) = sig {
        if signed(&key, "vesper rust release\n", sums, sig) {
            return Ok(());
        }
    }
    bail!("The Vesper Rust build's signature did not match, so it was not installed.")
}

fn verify_horizon(sums: &[u8], v1: Option<&str>, v2: Option<&str>, title: Option<&str>) -> Result<()> {
    let version = title.and_then(title_version);
    for key in HORIZON_KEYS.iter().map(|k| key_from(k)).collect::<Result<Vec<_>>>()? {
        // Per-build signature (`horizon release nightly-<date>-<commit>`), in SHA256SUMS.v2.sig or, on
        // GitLab, in SHA256SUMS.sig itself.
        if let Some(version) = &version {
            let msg = format!("horizon release {version}\n");
            if [v2, v1].into_iter().flatten().any(|sig| signed(&key, &msg, sums, sig)) {
                return Ok(());
            }
        }
        // Older channel signature, which Horizon still publishes beside the per-build one.
        if let Some(sig) = v1 {
            if signed(&key, "horizon release nightly\n", sums, sig) {
                return Ok(());
            }
        }
    }
    bail!("The Rust build's signature did not match Horizon's release key, so it was not installed. Try again later.")
}

fn digest_for(sums: &[u8], name: &str) -> Result<String> {
    let text = std::str::from_utf8(sums).context("SHA256SUMS is not text")?;
    for line in text.lines() {
        if let Some((hex, file)) = line.split_once(' ') {
            if file.trim_start_matches([' ', '*']) == name && hex.len() == 64 {
                return Ok(hex.to_ascii_lowercase());
            }
        }
    }
    bail!("The release has no {name}")
}

/// A small file (checksums, signatures, the mod list). A dropped connection or a server error is tried again, twice;
/// "not found" is not, so a source without the file gives way to the next one at once.
async fn http_bytes(url: &str) -> Result<Vec<u8>> {
    let mut attempt = 0;
    loop {
        attempt += 1;
        let result = async { Ok::<_, reqwest::Error>(client().get(url).send().await?.error_for_status()?.bytes().await?.to_vec()) }.await;
        match result {
            Ok(bytes) => return Ok(bytes),
            Err(e) if attempt < 3 && e.status().is_none_or(|s| s.is_server_error()) => {
                tokio::time::sleep(std::time::Duration::from_millis(700 * attempt)).await;
            }
            Err(e) => return Err(e.into()),
        }
    }
}

async fn sha256_file(path: &Path) -> Result<String> {
    let p = path.to_owned();
    tokio::task::spawn_blocking(move || -> Result<String> {
        use std::io::Read;
        let mut f = std::fs::File::open(p)?;
        let mut h = Sha256::new();
        let mut buf = [0u8; 65536];
        loop {
            let n = f.read(&mut buf)?;
            if n == 0 { break; }
            h.update(&buf[..n]);
        }
        Ok(hex::encode(h.finalize()))
    })
    .await?
}

/// Unpack the build's archive (`.zip`, or `.tar.gz` on Linux) into `dest`, keeping the programs' executable bits,
/// and drop the archive's single top-level folder if it has one.
fn extract(archive: &Path, dest: &Path) -> Result<()> {
    let _ = std::fs::remove_dir_all(dest);
    std::fs::create_dir_all(dest)?;
    let name = archive.to_string_lossy().to_ascii_lowercase();
    if name.ends_with(".tar.gz") || name.ends_with(".tgz") {
        let mut t = tar::Archive::new(flate2::read::GzDecoder::new(std::fs::File::open(archive)?));
        t.set_preserve_permissions(true);
        for e in t.entries()? {
            // unpack_in refuses any entry that would land outside `dest`.
            e?.unpack_in(dest)?;
        }
    } else {
        let mut z = zip::ZipArchive::new(std::fs::File::open(archive)?)?;
        for i in 0..z.len() {
            let mut e = z.by_index(i)?;
            let Some(rel) = e.enclosed_name() else { continue };
            let out = dest.join(rel);
            if e.is_dir() {
                std::fs::create_dir_all(&out)?;
                continue;
            }
            if let Some(p) = out.parent() { std::fs::create_dir_all(p)?; }
            std::io::copy(&mut e, &mut std::fs::File::create(&out)?)?;
            #[cfg(unix)]
            if let Some(mode) = e.unix_mode() {
                use std::os::unix::fs::PermissionsExt;
                std::fs::set_permissions(&out, std::fs::Permissions::from_mode(mode & 0o777))?;
            }
        }
    }
    hoist_single_folder(dest)
}

/// `dest/<only folder>/...` -> `dest/...`.
fn hoist_single_folder(dest: &Path) -> Result<()> {
    let entries: Vec<_> = std::fs::read_dir(dest)?.flatten().collect();
    let [only] = entries.as_slice() else { return Ok(()) };
    let inner = only.path();
    if !inner.is_dir() || inner.extension().is_some_and(|e| e == "app") {
        return Ok(());
    }
    let tmp = dest.with_extension("hoist");
    let _ = std::fs::remove_dir_all(&tmp);
    std::fs::rename(&inner, &tmp)?;
    std::fs::remove_dir(dest)?;
    std::fs::rename(&tmp, dest)?;
    Ok(())
}

/// A GitLab release's files: name -> download address, from its API answer's `assets.links`.
fn gitlab_links(release: &Value) -> std::collections::HashMap<String, String> {
    release["assets"]["links"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|l| {
            let name = l["name"].as_str()?;
            let url = l["direct_asset_url"].as_str().or_else(|| l["url"].as_str())?;
            url.starts_with("https://").then(|| (name.to_string(), url.to_string()))
        })
        .collect()
}

async fn fetch_from(app: &AppHandle, src: &Source) -> Result<(String, bool)> {
    let name = src.archive;
    // A GitLab release says where each of its files is; GitHub's and Vesper's are at fixed addresses.
    let release = match src.api {
        Some(api) => get_json::<Value>(api).await.ok(),
        None => None,
    };
    let links = release.as_ref().map(gitlab_links).unwrap_or_default();
    let url = |file: &str| links.get(file).cloned().unwrap_or_else(|| format!("{}/{file}", src.base));
    let sums = http_bytes(&url("SHA256SUMS")).await.context("Could not reach the Rust build's releases")?;
    let sig = http_bytes(&url("SHA256SUMS.sig")).await.ok().and_then(|b| String::from_utf8(b).ok());
    if src.vesper {
        verify_vesper(&sums, sig.as_deref())?;
    } else {
        let v2 = http_bytes(&url("SHA256SUMS.v2.sig")).await.ok().and_then(|b| String::from_utf8(b).ok());
        let title = release.as_ref().and_then(|v| v["name"].as_str().map(String::from));
        verify_horizon(&sums, sig.as_deref(), v2.as_deref(), title.as_deref())?;
    }

    let digest = digest_for(&sums, name)?;
    let id = digest[..12].to_string();
    let dir = build_dir(&id);
    if client_exe(&dir).exists() {
        return Ok((id, src.vesper));
    }
    let zip = paths::rust().join("tmp").join(name);
    let _ = tokio::fs::remove_file(&zip).await;
    let _ = tokio::fs::remove_file(format!("{}.part", zip.display())).await;
    download_all(app, "Downloading the Rust build", vec![Job { url: url(name), path: zip.clone(), sha1: None, size: None }]).await?;
    if sha256_file(&zip).await? != digest {
        let _ = tokio::fs::remove_file(&zip).await;
        bail!("The downloaded Rust build did not match its signed checksum, so it was not installed.");
    }
    let partial = paths::rust().join("builds").join(format!("{id}.partial"));
    let (z, p) = (zip.clone(), partial.clone());
    tokio::task::spawn_blocking(move || extract(&z, &p)).await??;
    let _ = std::fs::remove_dir_all(&dir);
    std::fs::rename(&partial, &dir)?;
    let _ = std::fs::remove_file(&zip);
    Ok((id, src.vesper))
}

/// Try Vesper's own build first, then the official one (GitHub, then GitLab, then Horizon's download server).
async fn fetch_latest(app: &AppHandle) -> Result<(String, bool)> {
    let mut last = anyhow!("No Rust build source is available");
    for src in sources() {
        match fetch_from(app, &src).await {
            Ok(r) => return Ok(r),
            Err(e) => last = e,
        }
    }
    Err(last)
}

/// Keep the current build and the previous one; remove the rest (and their prepared files).
fn prune(current: &str) {
    let Ok(rd) = std::fs::read_dir(paths::rust().join("builds")) else { return };
    let mut others: Vec<(std::time::SystemTime, String)> = rd
        .flatten()
        .filter_map(|e| {
            let n = e.file_name().to_string_lossy().to_string();
            (n != current && !n.ends_with(".partial")).then(|| (e.metadata().and_then(|m| m.modified()).unwrap_or(std::time::UNIX_EPOCH), n))
        })
        .collect();
    others.sort_by(|a, b| b.0.cmp(&a.0));
    for (_, n) in others.into_iter().skip(1) {
        let _ = std::fs::remove_dir_all(build_dir(&n));
        let _ = std::fs::remove_dir_all(paths::rust().join("prepared").join(&n));
    }
}

pub async fn ensure_build(app: &AppHandle) -> Result<Build> {
    let st = load_state();
    let have = (!st.build.is_empty() && client_exe(&build_dir(&st.build)).exists()).then(|| st.build.clone());
    if let Some(id) = &have {
        if now().saturating_sub(st.checked) < RECHECK_SECS {
            return Ok(Build { id: id.clone(), dir: build_dir(id) });
        }
    }
    match fetch_latest(app).await {
        Ok((id, vesper)) => {
            save_state(&State { build: id.clone(), checked: now(), vesper });
            prune(&id);
            Ok(Build { dir: build_dir(&id), id })
        }
        // Offline, or the release host is down: keep playing on the build we already have.
        Err(_) if have.is_some() => {
            let id = have.unwrap();
            Ok(Build { dir: build_dir(&id), id })
        }
        Err(e) => Err(e),
    }
}

// ---------- preparing the game's resources from the player's own Minecraft ----------

async fn launch_info(build: &Build) -> Result<Value> {
    let out = command(&prepare_exe(&build.dir)).arg("--launch-api").current_dir(&build.dir).output().await.context("Could not run horizon-prepare")?;
    if !out.status.success() {
        bail!("horizon-prepare: {}", String::from_utf8_lossy(&out.stderr).trim());
    }
    Ok(serde_json::from_slice(&out.stdout)?)
}

async fn ensure_prepared(app: &AppHandle, id: &str, build: &Build) -> Result<(PathBuf, String)> {
    let info = launch_info(build).await?;
    let mc = info["minecraft"].as_str().unwrap_or(MC_VERSION).to_string();
    let prepared = paths::rust().join("prepared").join(&build.id);

    let fresh = command(&prepare_exe(&build.dir)).arg("--check").arg("--output").arg(&prepared).current_dir(&build.dir).output().await.map(|o| o.status.success()).unwrap_or(false);
    if fresh {
        return Ok((prepared, mc));
    }

    stage(app, id, "Getting your Minecraft files");
    let v = mojang::resolve(&mc).await.with_context(|| format!("Could not get Minecraft {mc} from Mojang"))?;
    let game_dir = paths::game_dir(id);
    mojang::ensure_game(app, &v).await?;
    mojang::ensure_assets(app, &v, &game_dir).await?;
    let java = mojang::ensure_runtime(app, &v).await?;
    let java_home = java.parent().and_then(|p| p.parent()).ok_or_else(|| anyhow!("Unexpected Java folder"))?.to_path_buf();

    let s = &v["downloads"]["server"];
    let jar = paths::rust().join("server").join(&mc).join("server.jar");
    download_all(
        app,
        "Minecraft server file",
        vec![Job { url: s["url"].as_str().ok_or_else(|| anyhow!("Mojang lists no server file for {mc}"))?.into(), path: jar.clone(), sha1: s["sha1"].as_str().map(String::from), size: s["size"].as_u64() }],
    )
    .await?;

    stage(app, id, "Preparing Rust resources (a few minutes, first time only)");
    let mut c = command(&prepare_exe(&build.dir));
    c.current_dir(&build.dir)
        .args(["--prepare", "--server-jar"]).arg(&jar)
        .arg("--minecraft-dir").arg(paths::shared())
        .arg("--output").arg(&prepared)
        .args(["--complete", "--progress", "json", "--java-home"]).arg(&java_home)
        .stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = c.spawn().context("Could not start horizon-prepare")?;
    let mut stderr = child.stderr.take();
    let err_task = tokio::spawn(async move {
        let mut s = String::new();
        if let Some(e) = stderr.as_mut() { let _ = e.read_to_string(&mut s).await; }
        s
    });
    let mut lines = BufReader::new(child.stdout.take().unwrap()).lines();
    let mut error = None;
    while let Ok(Some(line)) = lines.next_line().await {
        let Ok(v) = serde_json::from_str::<Value>(&line) else { continue };
        if let Some(m) = v["message"].as_str() { launch::log(app, id, m, "out"); }
        if let Some(f) = v["fraction"].as_f64() {
            let _ = app.emit("progress", json!({"label": "Preparing Rust resources", "done": (f.clamp(0.0, 1.0) * 1000.0) as u64, "total": 1000}));
        }
        if let Some(e) = v["error"].as_str() { error = Some(e.to_string()); }
    }
    let status = child.wait().await?;
    let tail = err_task.await.unwrap_or_default();
    if !status.success() {
        let tail: Vec<&str> = tail.lines().rev().take(4).collect();
        bail!("Preparing Rust resources failed: {}", error.unwrap_or_else(|| tail.into_iter().rev().collect::<Vec<_>>().join(" ")));
    }
    Ok((prepared, mc))
}

// ---------- starting the game ----------

pub async fn play(app: AppHandle, running: &Running, mut inst: Instance, sess: Session) -> Result<()> {
    let id = inst.id.clone();
    stage(&app, &id, "Checking the Rust build");
    let build = ensure_build(&app).await?;
    let (prepared, mc) = ensure_prepared(&app, &id, &build).await?;
    if inst.mc_version != mc {
        inst.mc_version = mc;
    }

    let game = paths::game_dir(&id);
    let home = paths::instance_dir(&id).join("home");
    std::fs::create_dir_all(&game)?;
    std::fs::create_dir_all(&home)?;
    // The native mods built into the client start switched off; the player turns them on in the game.
    let _ = crate::horizon_mods::start_builtin_off(&id);
    // ...except the native half of a content mod that is on: without it the content mod does nothing.
    let _ = crate::horizon_mods::enable_companions(&id);

    stage(&app, &id, "Launching");
    let mut c = command(&client_exe(&build.dir));
    c.current_dir(&game)
        .arg("--resources").arg(&prepared)
        .arg("--game-dir").arg(&game)
        .arg("--home").arg(&home)
        .arg("--session-stdin")
        .stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped());
    let mut child = c.spawn().with_context(|| format!("Could not start {}", client_exe(&build.dir).display()))?;

    // The session goes in on standard input, never on the command line.
    let session = json!({"name": sess.name, "uuid": sess.uuid, "access_token": sess.token, "user_type": "msa"}).to_string();
    if let Some(mut stdin) = child.stdin.take() {
        stdin.write_all(session.as_bytes()).await?;
        let _ = stdin.shutdown().await;
    }

    inst.last_played = now();
    let _ = instances::save(&inst);
    launch::supervise(&app, running, id.clone(), child);
    stage(&app, &id, "Running");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mesh_terrain_is_off_on_m1_and_m2_only() {
        for chip in ["Apple M1", "Apple M1 Pro", "Apple M2", "Apple M2 Ultra", "Apple M1 (Virtual)"] {
            assert!(mesh_terrain_drops_ground(chip), "{chip}");
        }
        for chip in ["Apple M3", "Apple M4 Max", "Apple M10", "Apple M20", "Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz", ""] {
            assert!(!mesh_terrain_drops_ground(chip), "{chip}");
        }
    }

    // On an M1 or M2 Mac the game starts with mesh shaders off; elsewhere Vesper leaves the switch alone.
    #[test]
    fn the_game_gets_the_mesh_switch_only_where_needed() {
        if std::env::var_os(MESH_SHADER_ENV).is_some() {
            return;
        }
        let c = command(Path::new("game"));
        let set = c.as_std().get_envs().any(|(k, v)| k == MESH_SHADER_ENV && v == Some("0".as_ref()));
        println!("chip {:?}: mesh shaders off = {set}", mac_chip());
        assert_eq!(set, mesh_terrain_drops_ground(&mac_chip()));
    }

    #[test]
    fn horizon_comes_from_github_then_gitlab_then_its_download_server() {
        let horizon: Vec<_> = sources().into_iter().filter(|s| !s.vesper).map(|s| (s.base, s.api)).collect();
        assert_eq!(horizon, [(HORIZON_BASE, Some(API_RELEASE)), (GITLAB_BASE, Some(GITLAB_API)), (HORIZON_MIRROR, None)]);
    }

    /// SHA256SUMS from one Horizon source, checked as Play checks it (with the build's own signature when the source
    /// names the build). None when the source has no Nightly (GitLab, now).
    async fn signed_sums(src: &Source) -> Option<Vec<u8>> {
        let release = match src.api {
            Some(api) => get_json::<Value>(api).await.ok(),
            None => None,
        };
        let sums = match http_bytes(&format!("{}/SHA256SUMS", src.base)).await {
            Ok(sums) => sums,
            Err(e) => {
                println!("{}: no SHA256SUMS ({e:#})", src.base);
                return None;
            }
        };
        let sig = |f: &'static str| async move { http_bytes(&format!("{}/{f}", src.base)).await.ok().and_then(|b| String::from_utf8(b).ok()) };
        let (v1, v2) = (sig("SHA256SUMS.sig").await, sig("SHA256SUMS.v2.sig").await);
        let title = release.as_ref().and_then(|v| v["name"].as_str().map(String::from));
        println!("{}: {}", src.base, title.as_deref().unwrap_or("(no release name)"));
        verify_horizon(&sums, v1.as_deref(), v2.as_deref(), title.as_deref()).unwrap_or_else(|e| panic!("{}: {e}", src.base));
        let mut tampered = sums.clone();
        tampered.push(b'x');
        assert!(verify_horizon(&tampered, v1.as_deref(), v2.as_deref(), title.as_deref()).is_err());
        Some(sums)
    }

    /// Network: GitHub (and the download server, its fallback) have a Nightly that passes the launcher's own signature
    /// check, with an archive for every system Vesper runs on. `cargo test --bin vesper horizon_sources -- --ignored`
    #[tokio::test]
    #[ignore]
    async fn horizon_sources_are_signed_for_every_system() {
        let mut found = 0;
        for src in sources().into_iter().filter(|s| !s.vesper) {
            let Some(sums) = signed_sums(&src).await else {
                assert_eq!(src.base, GITLAB_BASE, "{} has no Nightly", src.base);
                continue;
            };
            found += 1;
            for archive in ["horizon-linux-x86_64.tar.gz", "horizon-macos-arm64.zip", "horizon-macos-x64.zip", "horizon-windows-x64.zip", "horizon-windows-arm64.zip"] {
                digest_for(&sums, archive).unwrap_or_else(|_| panic!("{archive} is not in {}'s SHA256SUMS", src.base));
            }
        }
        assert!(found >= 2, "GitHub and the download server both have a Nightly");
    }

    /// Network: this system's Horizon build, from GitHub, checked, unpacked and started the way
    /// Play does it (`--help` only: no window). `cargo test --bin vesper horizon_build_runs -- --ignored`
    #[tokio::test(flavor = "multi_thread")]
    #[ignore]
    async fn horizon_build_runs_on_this_system() {
        // GitHub, as Play tries it first.
        let src = sources().into_iter().find(|s| !s.vesper).unwrap();
        let sums = signed_sums(&src).await.expect("GitHub has Horizon's Nightly");
        let digest = digest_for(&sums, HORIZON_ARCHIVE).unwrap();
        let work = std::env::temp_dir().join("vesper-horizon-test");
        let _ = std::fs::remove_dir_all(&work);
        std::fs::create_dir_all(&work).unwrap();
        let archive = work.join(HORIZON_ARCHIVE);
        std::fs::write(&archive, http_bytes(&format!("{}/{HORIZON_ARCHIVE}", src.base)).await.unwrap()).unwrap();
        assert_eq!(sha256_file(&archive).await.unwrap(), digest, "the archive matches its signed checksum");
        let dir = work.join("build");
        extract(&archive, &dir).unwrap();
        let (client, prepare) = (client_exe(&dir), prepare_exe(&dir));
        assert!(client.is_file(), "no client in {}", dir.display());
        assert!(prepare.is_file(), "no horizon-prepare in {}", dir.display());
        let out = std::process::Command::new(&client).arg("--help").output().expect("the client starts");
        let text = String::from_utf8_lossy(&out.stdout).to_string() + &String::from_utf8_lossy(&out.stderr);
        println!("{} --help:\n{}", client.display(), text.lines().take(3).collect::<Vec<_>>().join("\n"));
        assert!(text.contains("Minecraft"), "unexpected --help output: {text}");
        let _ = std::fs::remove_dir_all(&work);
    }
}
