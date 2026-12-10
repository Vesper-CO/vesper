//! Horizon's own mod library (playhorizon.dev/mods) for "Rust" instances. It is the only mod source
//! Rust instances use: Java mods from Modrinth do not run in Horizon.
//!
//! The library is one file, `index.json`, built by github.com/horizon-rust/horizon-mods. Every download
//! is checked against it before it reaches the game folder: HTTPS from GitHub's or GitLab's release servers, the
//! size and SHA-256 the index lists, a plain file name, and the index's list of files taken down.
//!
//! What can be installed here: content mods (`.hmod`, no code: the game reads them from `horizon-mods/` when it
//! starts), resource packs (`.zip`, into `resourcepacks/`) and Horizon shader packs (`.hshader`, or an OptiFine/Iris
//! `.zip`, into `shaderpacks/`). Native mods (`.hnmod`, 100+ of the library) are Rust source that is compiled into
//! the game itself: Vesper's client is built with every native mod the library lists that applies and compiles on
//! that week's Horizon (see the `vesper-rust` build), so a mod the library gained shows up in the next build. They
//! show as "Built in", and are switched on and off in the game's Options > Mods or here. One that did not make it
//! into the installed build (it needs a newer build, or does not apply to this Horizon) is listed but not installable.
use crate::{download::client, error::CmdResult, instances, paths};
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::{collections::{HashMap, HashSet}, path::PathBuf, sync::{Arc, Mutex}, time::{Duration, Instant, SystemTime, UNIX_EPOCH}};

/// The library is on GitHub (github.com/horizon-rust/horizon-mods: its Pages site and releases). Horizon also mirrors
/// both on dl.playhorizon.dev, which is used when GitHub cannot be reached. Each: the index, and whether its files
/// are fetched from the mirror (the mirror's index still lists GitHub addresses).
const INDEX_URLS: [(&str, bool); 2] = [
    ("https://horizon-rust.github.io/horizon-mods/index.json", false),
    ("https://dl.playhorizon.dev/mods/pages/index.json", true),
];
/// GitHub address prefix -> mirror prefix, for a library read from the mirror.
const MIRRORS: [(&str, &str); 2] = [
    ("https://github.com/horizon-rust/horizon-mods/releases/download/", "https://dl.playhorizon.dev/mods/releases/"),
    ("https://horizon-rust.github.io/horizon-mods/", "https://dl.playhorizon.dev/mods/pages/"),
];

/// The mirror's address for one of the library's GitHub addresses (unchanged for any other address). Downloads stay
/// safe: the bytes are still checked against the index's size and SHA-256.
fn mirror(url: &str) -> String {
    for (old, new) in MIRRORS {
        if let Some(rest) = url.strip_prefix(old) {
            return format!("{new}{rest}");
        }
    }
    url.to_string()
}
const SITE: &str = "https://playhorizon.dev/mods";
const MAX_INDEX: usize = 16 << 20;
const MAX_FILE: u64 = 64 << 20;
const FRESH: Duration = Duration::from_secs(600);
const PAGE: usize = 20;
/// A project listed in the last week is marked New.
const NEW_DAYS: u64 = 7;

// ---------- the index ----------

#[derive(Deserialize, Clone, Default)]
struct Index {
    #[serde(default)]
    schema: u32,
    #[serde(default)]
    projects: Vec<Value>,
    #[serde(default)]
    revoked: Vec<Revoked>,
}

#[derive(Deserialize, Clone)]
struct Revoked {
    id: String,
    #[serde(default)]
    sha256: Option<String>,
}

#[derive(Deserialize, Clone)]
struct Project {
    id: String,
    kind: String,
    name: String,
    #[serde(default)]
    summary: String,
    #[serde(default)]
    description: String,
    #[serde(default)]
    authors: Vec<String>,
    #[serde(default)]
    license: String,
    #[serde(default)]
    source: String,
    #[serde(default)]
    icon: Option<String>,
    #[serde(default)]
    categories: Vec<String>,
    #[serde(default)]
    downloads: u64,
    #[serde(default)]
    stars: u64,
    /// The newest version's date (`2026-10-24`), set by the library's publish job.
    #[serde(default)]
    updated: String,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    owners: Vec<String>,
    #[serde(default)]
    screenshots: Vec<String>,
    /// The author's minisign key: when set, every version is signed with it.
    #[serde(default)]
    key: Option<String>,
    #[serde(default)]
    versions: Vec<Version>,
}

#[derive(Deserialize, Clone)]
struct Version {
    version: String,
    #[serde(default)]
    game: String,
    #[serde(default)]
    published: String,
    #[serde(default)]
    changelog: String,
    #[serde(default)]
    side: String,
    #[serde(default)]
    capabilities: Vec<String>,
    /// A native mod's Horizon commits that horizon-mixins refused it on (the registry tests every one daily).
    #[serde(default)]
    broken_on: Vec<Value>,
    file: File,
}

#[derive(Deserialize, Clone)]
struct File {
    name: String,
    url: String,
    size: u64,
    sha256: String,
    #[serde(default)]
    signature: Option<String>,
}

struct Loaded {
    at: Instant,
    projects: Arc<Vec<Project>>,
    revoked: Arc<Vec<Revoked>>,
    /// Ids the library gained in the last week (seen first by this Vesper after its first look).
    new: Arc<HashSet<String>>,
}
static LOADED: Mutex<Option<Loaded>> = Mutex::new(None);

fn cache_path() -> PathBuf { paths::rust().join("horizon-index.json") }

/// `from_mirror`: the index came from dl.playhorizon.dev because GitHub failed, so its files are fetched there too.
fn parse(text: &str, from_mirror: bool) -> Result<(Vec<Project>, Vec<Revoked>)> {
    let idx: Index = serde_json::from_str(text).context("The Horizon mod library is not valid JSON")?;
    if idx.schema != 1 {
        bail!("The Horizon mod library uses a newer format (schema {}). Update Vesper.", idx.schema);
    }
    // A project this build cannot read is skipped, never fatal for the rest.
    let mut projects: Vec<Project> = idx.projects.into_iter().filter_map(|v| serde_json::from_value::<Project>(v).ok()).collect();
    for p in projects.iter_mut().filter(|_| from_mirror) {
        if let Some(icon) = &mut p.icon {
            *icon = mirror(icon);
        }
        for s in &mut p.screenshots {
            *s = mirror(s);
        }
        for v in &mut p.versions {
            v.file.url = mirror(&v.file.url);
        }
    }
    Ok((projects, idx.revoked))
}

type Lib = (Arc<Vec<Project>>, Arc<Vec<Revoked>>, Arc<HashSet<String>>);

fn fresh() -> Option<Lib> {
    let g = LOADED.lock().unwrap();
    g.as_ref().filter(|l| l.at.elapsed() < FRESH).map(|l| (l.projects.clone(), l.revoked.clone(), l.new.clone()))
}

fn unix_now() -> u64 { SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0) }

/// Which projects are new: the first look records every id (none of those is new), and an id that turns up later
/// is new for a week, so the page can show what the library gained since Vesper last looked.
#[derive(Serialize, Deserialize, Default)]
struct Seen {
    since: u64,
    ids: HashMap<String, u64>,
}
fn seen_ids_path() -> PathBuf { paths::rust().join("horizon-seen.json") }
fn track_new(projects: &[Project]) -> HashSet<String> {
    let now = unix_now();
    let mut seen: Seen = std::fs::read(seen_ids_path()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
    let first = seen.since == 0;
    if first {
        seen.since = now;
    }
    let mut changed = first;
    for p in projects {
        if !seen.ids.contains_key(&p.id) {
            seen.ids.insert(p.id.clone(), if first { 0 } else { now });
            changed = true;
        }
    }
    if changed {
        let _ = std::fs::create_dir_all(paths::rust());
        if let Ok(b) = serde_json::to_vec(&seen) {
            let _ = std::fs::write(seen_ids_path(), b);
        }
    }
    seen.ids.into_iter().filter(|(_, t)| *t > 0 && now.saturating_sub(*t) < NEW_DAYS * 86_400).map(|(k, _)| k).collect()
}

async fn fetch_text() -> Result<(String, bool)> {
    let mut last = anyhow!("Could not reach the Horizon mod library");
    for (url, from_mirror) in INDEX_URLS {
        match fetch_text_from(url).await {
            Ok(t) => return Ok((t, from_mirror)),
            Err(e) => last = e,
        }
    }
    Err(last)
}

async fn fetch_text_from(url: &str) -> Result<String> {
    let r = client().get(url).send().await.context("Could not reach the Horizon mod library")?;
    let r = r.error_for_status().context("The Horizon mod library did not answer")?;
    let b = r.bytes().await?;
    if b.len() > MAX_INDEX {
        bail!("The Horizon mod library is larger than expected");
    }
    Ok(String::from_utf8(b.to_vec())?)
}

/// The library: the copy fetched in the last ten minutes, else a fresh one (kept on disk), else the
/// copy kept last time, so browsing still works offline.
async fn library() -> Result<Lib> {
    if let Some(l) = fresh() {
        return Ok(l);
    }
    let fetched = match fetch_text().await {
        Ok((text, from_mirror)) => parse(&text, from_mirror).map(|p| (p, text)),
        Err(e) => Err(e),
    };
    let (projects, revoked, online) = match fetched {
        Ok(((p, r), text)) => {
            let _ = std::fs::create_dir_all(paths::rust());
            let _ = std::fs::write(cache_path(), text);
            (p, r, true)
        }
        Err(e) => match std::fs::read_to_string(cache_path()).ok().and_then(|k| parse(&k, false).ok()) {
            Some((p, r)) => (p, r, false),
            None => return Err(e),
        },
    };
    let new = if online { track_new(&projects) } else { HashSet::new() };
    let (projects, revoked, new) = (Arc::new(projects), Arc::new(revoked), Arc::new(new));
    *LOADED.lock().unwrap() = Some(Loaded { at: Instant::now(), projects: projects.clone(), revoked: revoked.clone(), new: new.clone() });
    Ok((projects, revoked, new))
}

fn is_revoked(revoked: &[Revoked], id: &str, sha: &str) -> bool {
    revoked.iter().any(|r| r.id == id && r.sha256.as_ref().map_or(true, |h| h.eq_ignore_ascii_case(sha)))
}

/// The newest version made for this Minecraft version that was not taken down. A pack that names no game fits any.
fn pick<'a>(p: &'a Project, revoked: &[Revoked], game: &str) -> Option<&'a Version> {
    let any = p.kind != "mod" && p.kind != "native-mod";
    p.versions.iter().find(|v| (v.game == game || (any && v.game.is_empty())) && !is_revoked(revoked, &p.id, &v.file.sha256))
}

/// A `.hmod` with code is not run by the game any more; only content (capability `registries`) is.
fn has_code(v: &Version) -> bool {
    v.file.name.ends_with(".hmod") && v.capabilities.iter().any(|c| c != "registries")
}

/// Where a kind's file goes in the game folder.
#[derive(Clone, Copy, PartialEq)]
enum Place {
    Mod,
    Resource,
    Shader,
}
fn place(kind: &str, file: &str) -> Option<Place> {
    match kind {
        "mod" if file.ends_with(".hmod") => Some(Place::Mod),
        "resourcepack" if file.ends_with(".zip") => Some(Place::Resource),
        "shader" if file.ends_with(".hshader") => Some(Place::Shader),
        "shaderpack" if file.ends_with(".zip") => Some(Place::Shader),
        _ => None,
    }
}
fn dir_for(inst: &str, place: Place) -> PathBuf {
    match place {
        Place::Mod => mods_dir(inst),
        Place::Resource => paths::game_dir(inst).join("resourcepacks"),
        Place::Shader => paths::game_dir(inst).join("shaderpacks"),
    }
}
/// The kind an installed item was (old manifests have none: a mod).
fn item_place(i: &Item) -> Place {
    match i.kind.as_str() {
        "resourcepack" => Place::Resource,
        "shader" | "shaderpack" => Place::Shader,
        _ => Place::Mod,
    }
}

/// "builtin" (a native mod compiled into the installed client), "ok" (installable), "pending" (a native mod that is
/// in Vesper's newest build but not in the installed one yet), "native" (a native mod that is in no build), "code" (a code mod the game no longer runs),
/// "version" (nothing for this Minecraft version), "other" (a kind that is not installed here: modpacks, worlds...).
fn support(p: &Project, revoked: &[Revoked], game: &str, latest: &HashSet<String>) -> &'static str {
    if p.kind == "native-mod" {
        return if crate::rust::builtin_ids().contains(&p.id) {
            "builtin"
        } else if latest.contains(&p.id) {
            "pending"
        } else {
            "native"
        };
    }
    if !matches!(p.kind.as_str(), "mod" | "resourcepack" | "shader" | "shaderpack") {
        return "other";
    }
    match pick(p, revoked, game) {
        None => "version",
        Some(v) if has_code(v) => "code",
        Some(v) if place(&p.kind, &v.file.name).is_none() => "other",
        Some(_) => "ok",
    }
}

/// Whether the newest version of a native mod was refused by horizon-mixins on a recent Horizon (the registry tries
/// every native mod each day): such a mod is likely missing from the build.
fn broken(p: &Project) -> bool {
    p.kind == "native-mod" && p.versions.first().is_some_and(|v| !v.broken_on.is_empty())
}

// ---------- what is installed in an instance ----------

#[derive(Serialize, Deserialize, Clone)]
struct Item {
    id: String,
    title: String,
    version: String,
    filename: String,
    sha256: String,
    #[serde(default)]
    icon: String,
    /// The library kind: `mod` (also what old manifests mean), `resourcepack`, `shader`, `shaderpack`.
    #[serde(default)]
    kind: String,
}

fn manifest_path(inst: &str) -> PathBuf { paths::instance_dir(inst).join("vesper-horizon.json") }
fn read_items(inst: &str) -> Vec<Item> {
    std::fs::read(manifest_path(inst)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}
fn write_items(inst: &str, items: &[Item]) -> Result<()> {
    std::fs::write(manifest_path(inst), serde_json::to_vec_pretty(items)?)?;
    Ok(())
}
fn mods_dir(inst: &str) -> PathBuf { paths::game_dir(inst).join("horizon-mods") }

// The game keeps which content mods are on in `horizon-mods.txt`, one `mod.<id>:true` line each
// (docs/mods.md). A mod that has no line is off.
fn settings_path(inst: &str) -> PathBuf { paths::game_dir(inst).join("horizon-mods.txt") }
fn key(id: &str) -> String { format!("mod.{id}:") }
fn is_enabled(inst: &str, id: &str) -> bool {
    let k = format!("{}true", key(id));
    std::fs::read_to_string(settings_path(inst)).map(|t| t.lines().any(|l| l.trim() == k)).unwrap_or(false)
}
fn set_enabled(inst: &str, id: &str, on: bool) -> Result<()> {
    let k = key(id);
    let text = std::fs::read_to_string(settings_path(inst)).unwrap_or_default();
    let mut lines: Vec<String> = text.lines().filter(|l| !l.trim_start().starts_with(&k)).map(String::from).collect();
    if on {
        lines.push(format!("{k}true"));
    }
    let mut out = lines.join("\n");
    if !out.is_empty() {
        out.push('\n');
    }
    std::fs::create_dir_all(paths::game_dir(inst))?;
    std::fs::write(settings_path(inst), out)?;
    Ok(())
}

// ---------- built-in native mods start off ----------

/// `text` (a `horizon-mods.txt`) with a `mod.<id>:false` line added for each id that has no line yet.
fn with_off_lines(text: &str, ids: &[String]) -> String {
    let mut out = text.to_string();
    for id in ids {
        let k = key(id);
        if !out.lines().any(|l| l.trim_start().starts_with(&k)) {
            if !out.is_empty() && !out.ends_with('\n') {
                out.push('\n');
            }
            out.push_str(&format!("{k}false\n"));
        }
    }
    out
}

fn seen_path(inst: &str) -> PathBuf { paths::instance_dir(inst).join("vesper-native-seen.json") }
fn read_seen(inst: &str) -> Vec<String> {
    std::fs::read(seen_path(inst)).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}
fn write_seen(inst: &str, seen: &[String]) -> Result<()> {
    std::fs::write(seen_path(inst), serde_json::to_vec(seen)?)?;
    Ok(())
}

/// Native mods compiled into the game are on in the game until switched off. Vesper starts them off:
/// the first time an instance meets a built-in mod it writes `mod.<id>:false` for it, once, and
/// remembers it did. After that the choice is the player's, made here or in the game under
/// Options > Mods. A mod the player already has a line for (on or off) is left as it is.
pub fn start_builtin_off(inst: &str) -> Result<()> {
    let ids = crate::rust::builtin_ids();
    if ids.is_empty() {
        return Ok(());
    }
    let mut seen = read_seen(inst);
    let fresh: Vec<String> = ids.into_iter().filter(|i| !seen.contains(i)).collect();
    if fresh.is_empty() {
        return Ok(());
    }
    let text = std::fs::read_to_string(settings_path(inst)).unwrap_or_default();
    let out = with_off_lines(&text, &fresh);
    if out != text {
        std::fs::create_dir_all(paths::game_dir(inst))?;
        std::fs::write(settings_path(inst), out)?;
    }
    seen.extend(fresh);
    write_seen(inst, &seen)
}

/// The built-in native mod a content mod needs, if the installed client has one: Horizon's convention is
/// `<id>_native` (the game says "Install <id>_native too" when it is off). A content mod is useless without it.
fn companion(id: &str) -> Option<String> {
    if id.ends_with("_native") {
        return None;
    }
    let c = format!("{id}_native");
    crate::rust::builtin_ids().contains(&c).then_some(c)
}

/// The content half of a built-in native mod (`<id>_native` -> `<id>`). Some native mods carry it inside them and
/// unpack it into `.horizon-cache/<id>-embedded-content.hmod` the first time they run; it stays there, and keeps
/// loading, after the native mod is switched off, and its check then tells the player the native half is missing.
fn content_half(native: &str) -> Option<&str> {
    native.strip_suffix("_native").filter(|b| !b.is_empty())
}

/// `mod.<id>:true` / `:false` for the instance, if it says something else now. Every other line is kept.
fn write_line(inst: &str, id: &str, on: bool) -> Result<()> {
    let k = key(id);
    let text = std::fs::read_to_string(settings_path(inst)).unwrap_or_default();
    let want = format!("{k}{on}");
    if text.lines().any(|l| l.trim() == want) && text.lines().filter(|l| l.trim_start().starts_with(&k)).count() == 1 {
        return Ok(());
    }
    let mut lines: Vec<String> = text.lines().filter(|l| !l.trim_start().starts_with(&k)).map(String::from).collect();
    lines.push(want);
    std::fs::create_dir_all(paths::game_dir(inst))?;
    std::fs::write(settings_path(inst), lines.join("\n") + "\n")?;
    Ok(())
}

/// Keeps the two halves of each split mod together. Run before each launch:
/// - a content mod that is on gets its native half switched on (an instance whose content mods were installed
///   while their native mods started off then works without a visit to Options);
/// - a built-in native mod's content half follows it: off when the native mod is off (so content it unpacked
///   earlier does not load on its own and complain), on when it is on.
pub fn enable_companions(inst: &str) -> Result<()> {
    let text = std::fs::read_to_string(settings_path(inst)).unwrap_or_default();
    let on: Vec<String> = text
        .lines()
        .filter_map(|l| l.trim().strip_prefix("mod.")?.strip_suffix(":true").map(String::from))
        .collect();
    for id in on {
        if let Some(c) = companion(&id) {
            if !native_on(inst, &c) {
                set_native(inst, &c, true)?;
            }
        }
    }
    let cache = paths::game_dir(inst).join(".horizon-cache");
    let text = std::fs::read_to_string(settings_path(inst)).unwrap_or_default();
    for native in crate::rust::builtin_ids() {
        let Some(base) = content_half(&native) else { continue };
        let has_line = text.lines().any(|l| l.trim_start().starts_with(&key(base)));
        let unpacked = cache.join(format!("{base}-embedded-content.hmod"));
        if has_line || unpacked.exists() {
            let on = native_on(inst, &native);
            write_line(inst, base, on)?;
            // Content a switched-off native mod unpacked earlier is a leftover: the native mod writes it again
            // when it next runs.
            if !on {
                let _ = std::fs::remove_file(&unpacked);
            }
        }
    }
    Ok(())
}

/// Whether a built-in mod is on for the instance: its line says so, and with no line yet it is off
/// until the first launch writes one (the game itself would treat a missing line as on).
fn native_on(inst: &str, id: &str) -> bool {
    let text = std::fs::read_to_string(settings_path(inst)).unwrap_or_default();
    let k = key(id);
    match text.lines().map(str::trim).find_map(|l| l.strip_prefix(k.as_str())) {
        Some(v) => v.trim() == "true",
        None => read_seen(inst).iter().any(|s| s == id),
    }
}

/// Writes `mod.<id>:true` or `:false` and keeps every other line (the game's key choices, content mods).
fn set_native(inst: &str, id: &str, on: bool) -> Result<()> {
    write_line(inst, id, on)?;
    // Its content half (embedded, or installed from the library) switches with it.
    if let Some(base) = content_half(id) {
        write_line(inst, base, on)?;
    }
    // The player has decided: the first-launch step must not touch it again.
    let mut seen = read_seen(inst);
    if !seen.iter().any(|s| s == id) {
        seen.push(id.to_string());
        write_seen(inst, &seen)?;
    }
    Ok(())
}

// ---------- installing ----------

/// Files come from GitHub's or GitLab's release servers, as the index promises (docs/api/mod-index.md), or from
/// Horizon's own mirror of the library's releases.
fn check_url(url: &str) -> Result<()> {
    let release = (url.starts_with("https://github.com/") && url.contains("/releases/download/"))
        || (url.starts_with("https://gitlab.com/") && url.contains("/-/releases/") && url.contains("/downloads/"))
        || url.starts_with("https://dl.playhorizon.dev/mods/releases/");
    let ok = release && !url.contains("..") && !url.contains('?') && !url.contains('#');
    if !ok {
        bail!("The library lists a download that is not on a release server Vesper trusts, so it was not installed.");
    }
    Ok(())
}

/// A signed project's file must carry a signature that verifies with the project's minisign key; an unsigned
/// project (no key) is installed on its checksum alone, as the library says.
fn verify_signature(bytes: &[u8], key: &str, signature: Option<&str>, name: &str) -> Result<()> {
    let sig = signature.filter(|s| !s.trim().is_empty()).ok_or_else(|| anyhow!("{name} comes from a project with a signing key but has no signature, so it was not installed."))?;
    let pk = minisign_verify::PublicKey::from_base64(key.trim()).map_err(|_| anyhow!("The library lists an unreadable signing key for {name}, so it was not installed."))?;
    let sg = minisign_verify::Signature::decode(sig).map_err(|_| anyhow!("The signature of {name} is unreadable, so it was not installed."))?;
    pk.verify(bytes, &sg, true).map_err(|_| anyhow!("The signature of {name} does not match its project's key, so it was not installed."))
}

async fn download_checked(f: &File, kind: &str, key: Option<&str>) -> Result<Vec<u8>> {
    check_url(&f.url)?;
    paths::safe_file_name(&f.name)?;
    if place(kind, &f.name).is_none() {
        bail!("Unexpected file type: {}", f.name);
    }
    if f.size == 0 || f.size > MAX_FILE || f.sha256.len() != 64 || !f.sha256.chars().all(|c| c.is_ascii_hexdigit()) {
        bail!("The library lists {} without a usable size and checksum, so it was not installed.", f.name);
    }
    let r = client().get(&f.url).send().await.with_context(|| format!("Could not download {}", f.name))?;
    let r = r.error_for_status().with_context(|| format!("Could not download {}", f.name))?;
    if r.content_length().is_some_and(|n| n > MAX_FILE) {
        bail!("{} is larger than the library says", f.name);
    }
    let bytes = r.bytes().await?.to_vec();
    if bytes.len() as u64 != f.size {
        bail!("{} is not the size the library lists, so it was not installed.", f.name);
    }
    if hex::encode(Sha256::digest(&bytes)) != f.sha256.to_ascii_lowercase() {
        bail!("{} did not match its checksum, so it was not installed.", f.name);
    }
    if let Some(key) = key.filter(|k| !k.trim().is_empty()) {
        verify_signature(&bytes, key, f.signature.as_deref(), &f.name)?;
    }
    Ok(bytes)
}

async fn install_one(inst: &str, game: &str, p: &Project, revoked: &[Revoked]) -> Result<()> {
    match support(p, revoked, game, &HashSet::new()) {
        "ok" => {}
        "builtin" => bail!("{} is already built into the game.", p.name),
        "native" => bail!("{} is a native mod: it has to be compiled into the game, and is not in this build of it. Vesper's client is rebuilt every week with the native mods the library lists.", p.name),
        "code" => bail!("{} contains code that the game no longer runs.", p.name),
        "other" => bail!("Vesper cannot install a {} yet.", p.kind),
        _ => bail!("{} has no version for Minecraft {game}.", p.name),
    }
    let v = pick(p, revoked, game).ok_or_else(|| anyhow!("{} has no version for Minecraft {game}.", p.name))?;
    let pl = place(&p.kind, &v.file.name).ok_or_else(|| anyhow!("Unexpected file type: {}", v.file.name))?;
    let bytes = download_checked(&v.file, &p.kind, p.key.as_deref()).await?;

    let dir = dir_for(inst, pl);
    std::fs::create_dir_all(&dir)?;
    let part = dir.join(format!(".{}.part", v.file.name));
    std::fs::write(&part, &bytes)?;
    std::fs::rename(&part, dir.join(&v.file.name))?;

    let mut items = read_items(inst);
    if let Some(pos) = items.iter().position(|i| i.id == p.id) {
        let old = items.remove(pos);
        if old.filename != v.file.name {
            let _ = std::fs::remove_file(dir_for(inst, item_place(&old)).join(&old.filename));
        }
    }
    items.push(Item { id: p.id.clone(), title: p.name.clone(), version: v.version.clone(), filename: v.file.name.clone(), sha256: v.file.sha256.to_ascii_lowercase(), icon: p.icon.clone().unwrap_or_default(), kind: p.kind.clone() });
    write_items(inst, &items)?;
    // A mod is installed switched on: the game's Options > Mods still has the switch. Packs are picked in the game.
    if pl == Place::Mod {
        set_enabled(inst, &p.id, true)?;
        if let Some(c) = companion(&p.id) {
            set_native(inst, &c, true)?;
        }
    }
    Ok(())
}

fn load_rust_instance(id: &str) -> Result<instances::Instance> {
    let inst = instances::load(id)?;
    if inst.loader != "rust" {
        bail!("The Horizon mod library is only for Rust instances.");
    }
    Ok(inst)
}

// ---------- commands ----------

fn hit(p: &Project, support: &str, installed: Option<&Item>, game: &str, revoked: &[Revoked], new: &HashSet<String>) -> Value {
    let newest = pick(p, revoked, game).map(|v| v.version.clone()).unwrap_or_default();
    json!({
        "id": p.id, "kind": p.kind, "name": p.name, "summary": p.summary,
        "authors": p.authors, "icon": p.icon, "downloads": p.downloads, "stars": p.stars, "updated": p.updated,
        "categories": p.categories, "version": newest, "support": support,
        "installed": installed.is_some(),
        "update": installed.is_some_and(|i| !newest.is_empty() && i.version != newest),
        "new": new.contains(&p.id), "broken": broken(p),
    })
}

/// Ids of the native mods in Vesper's newest published build (empty when unknown).
async fn latest_ids() -> HashSet<String> {
    crate::rust::latest_mods().await.iter().filter_map(|m| m["id"].as_str().map(String::from)).collect()
}

/// The groups of the Horizon page: content mods, native mods, and packs (resource and shader).
fn in_group(p: &Project, group: &str) -> bool {
    match group {
        "native" => p.kind == "native-mod",
        "mods" => matches!(p.kind.as_str(), "mod" | "native-mod"),
        "packs" => matches!(p.kind.as_str(), "resourcepack" | "shader" | "shaderpack"),
        _ => p.kind == "mod",
    }
}

/// `kind` is "mods" (content and native mods together), "mod", "native" or "packs"; `sort` is "relevance", "downloads", "stars", "updated", "new" or "name";
/// `category` is one of the categories this call returns, or empty.
#[tauri::command]
pub async fn horizon_search(instance_id: String, query: String, kind: String, sort: String, category: String, offset: usize) -> CmdResult<Value> {
    let inst = load_rust_instance(&instance_id)?;
    let (projects, revoked, new) = library().await?;
    let items = read_items(&instance_id);
    let latest: HashSet<String> = latest_ids().await;
    let words: Vec<String> = query.to_lowercase().split_whitespace().map(String::from).collect();
    let group: Vec<&Project> = projects.iter().filter(|p| in_group(p, &kind)).collect();
    // The categories of this group, most used first, so the page can offer them as a filter.
    let mut counts: HashMap<&str, usize> = HashMap::new();
    for p in &group {
        for c in &p.categories {
            *counts.entry(c.as_str()).or_default() += 1;
        }
    }
    let mut cats: Vec<(&str, usize)> = counts.into_iter().collect();
    cats.sort_by(|a, b| b.1.cmp(&a.1).then(a.0.cmp(b.0)));
    let categories: Vec<Value> = cats.into_iter().map(|(n, c)| json!({ "name": n, "count": c })).collect();

    let mut found: Vec<&Project> = group
        .into_iter()
        .filter(|p| category.is_empty() || p.categories.iter().any(|c| *c == category))
        .filter(|p| {
            let hay = format!("{} {} {} {} {} {}", p.id, p.name, p.summary, p.authors.join(" "), p.categories.join(" "), p.tags.join(" ")).to_lowercase();
            words.iter().all(|w| hay.contains(w.as_str()))
        })
        .collect();
    let rank = |p: &Project| match support(p, &revoked, &inst.mc_version, &latest) { "builtin" => 0, "ok" | "pending" => 1, _ => 2 };
    match sort.as_str() {
        "downloads" => found.sort_by_key(|p| std::cmp::Reverse(p.downloads)),
        "stars" => found.sort_by_key(|p| (std::cmp::Reverse(p.stars), std::cmp::Reverse(p.downloads))),
        "updated" => found.sort_by(|a, b| b.updated.cmp(&a.updated).then(b.downloads.cmp(&a.downloads))),
        "new" => found.sort_by(|a, b| new.contains(&b.id).cmp(&new.contains(&a.id)).then(b.updated.cmp(&a.updated))),
        "name" => found.sort_by_key(|p| p.name.to_lowercase()),
        // What is in the game first, then what can be installed, then the rest; the most downloaded first.
        _ => found.sort_by_key(|p| (rank(p), std::cmp::Reverse(p.downloads))),
    }
    let total = found.len();
    let built: HashSet<String> = crate::rust::builtin_ids().into_iter().collect();
    let pending = latest.iter().filter(|i| !built.contains(*i)).count();
    let hits: Vec<Value> = found
        .into_iter()
        .skip(offset)
        .take(PAGE)
        .map(|p| {
            let mut h = hit(p, support(p, &revoked, &inst.mc_version, &latest), items.iter().find(|i| i.id == p.id), &inst.mc_version, &revoked, &new);
            if built.contains(&p.id) {
                h["on"] = json!(native_on(&instance_id, &p.id));
            }
            h
        })
        .collect();
    Ok(json!({ "hits": hits, "total": total, "categories": categories, "pending": pending }))
}

#[tauri::command]
pub async fn horizon_project(instance_id: String, id: String) -> CmdResult<Value> {
    let inst = load_rust_instance(&instance_id)?;
    let (projects, revoked, new) = library().await?;
    let p = projects.iter().find(|p| p.id == id).ok_or_else(|| anyhow!("That mod is not in the library"))?;
    let items = read_items(&instance_id);
    let latest = latest_ids().await;
    let mut v = hit(p, support(p, &revoked, &inst.mc_version, &latest), items.iter().find(|i| i.id == p.id), &inst.mc_version, &revoked, &new);
    v["description"] = json!(p.description);
    v["license"] = json!(p.license);
    v["source"] = json!(p.source);
    v["page"] = json!(format!("{SITE}/{}", p.id));
    v["tags"] = json!(p.tags);
    v["owners"] = json!(p.owners);
    v["signed"] = json!(p.key.as_ref().is_some_and(|k| !k.trim().is_empty()));
    v["screenshots"] = json!(p.screenshots.iter().filter(|u| u.starts_with("https://")).take(6).collect::<Vec<_>>());
    v["versions"] = json!(p
        .versions
        .iter()
        .take(8)
        .map(|x| json!({
            "version": x.version, "game": x.game, "published": x.published, "side": x.side,
            "changelog": x.changelog.chars().take(600).collect::<String>(),
            "taken_down": is_revoked(&revoked, &p.id, &x.file.sha256), "broken": !x.broken_on.is_empty(),
        }))
        .collect::<Vec<_>>());
    if v["support"] == "builtin" {
        v["on"] = json!(native_on(&instance_id, &p.id));
    }
    Ok(v)
}

#[tauri::command]
pub async fn horizon_install(instance_id: String, id: String) -> CmdResult<String> {
    let inst = load_rust_instance(&instance_id)?;
    let (projects, revoked, _) = library().await?;
    let p = projects.iter().find(|p| p.id == id).ok_or_else(|| anyhow!("That mod is not in the library"))?;
    install_one(&instance_id, &inst.mc_version, p, &revoked).await?;
    Ok(p.name.clone())
}

/// The native mods built into the installed client, with whether each is on for this instance.
#[tauri::command]
pub fn horizon_builtin(instance_id: String) -> CmdResult<Vec<Value>> {
    paths::safe_id(&instance_id)?;
    Ok(crate::rust::builtin_mods()
        .into_iter()
        .map(|m| {
            let id = m["id"].as_str().unwrap_or("").to_string();
            json!({
                "project_id": id, "title": m["name"], "version_name": m["version"], "icon": m["icon"],
                "summary": m["summary"], "kind": "mod", "source": "native", "enabled": native_on(&instance_id, &id),
            })
        })
        .collect())
}

/// Switches a built-in mod on or off for the instance (takes effect the next time the game starts).
#[tauri::command]
pub fn horizon_native_toggle(instance_id: String, id: String) -> CmdResult<bool> {
    paths::safe_id(&instance_id)?;
    if !crate::rust::builtin_ids().contains(&id) {
        return Err(anyhow!("That mod is not built into this game").into());
    }
    let on = !native_on(&instance_id, &id);
    set_native(&instance_id, &id, on)?;
    Ok(on)
}

#[tauri::command]
pub fn horizon_installed(instance_id: String) -> CmdResult<Vec<Value>> {
    paths::safe_id(&instance_id)?;
    Ok(read_items(&instance_id)
        .into_iter()
        .filter(|i| dir_for(&instance_id, item_place(i)).join(&i.filename).exists())
        .map(|i| {
            let pl = item_place(&i);
            json!({
                "project_id": i.id, "title": i.title, "version_name": i.version, "icon": i.icon,
                "filename": i.filename, "kind": if i.kind.is_empty() { "mod" } else { i.kind.as_str() }, "source": "horizon",
                // Only mods have a switch here; a pack is picked in the game's own menus.
                "enabled": pl != Place::Mod || is_enabled(&instance_id, &i.id), "switch": pl == Place::Mod,
            })
        })
        .collect())
}

#[tauri::command]
pub fn horizon_toggle(instance_id: String, id: String) -> CmdResult<bool> {
    paths::safe_id(&instance_id)?;
    if !read_items(&instance_id).iter().any(|i| i.id == id) {
        return Err(anyhow!("That mod is not installed").into());
    }
    let on = !is_enabled(&instance_id, &id);
    set_enabled(&instance_id, &id, on)?;
    // The two halves of a split mod switch together.
    if let Some(c) = companion(&id) {
        set_native(&instance_id, &c, on)?;
    }
    Ok(on)
}

#[tauri::command]
pub fn horizon_remove(instance_id: String, id: String) -> CmdResult<()> {
    paths::safe_id(&instance_id)?;
    let mut items = read_items(&instance_id);
    let mut was_mod = true;
    if let Some(i) = items.iter().find(|i| i.id == id) {
        paths::safe_file_name(&i.filename)?;
        was_mod = item_place(i) == Place::Mod;
        let _ = std::fs::remove_file(dir_for(&instance_id, item_place(i)).join(&i.filename));
    }
    items.retain(|i| i.id != id);
    write_items(&instance_id, &items)?;
    if was_mod {
        set_enabled(&instance_id, &id, false)?;
    }
    Ok(())
}

/// Install the newest version of everything installed that has a newer one; returns how many.
#[tauri::command]
pub async fn horizon_update_all(instance_id: String) -> CmdResult<usize> {
    let inst = load_rust_instance(&instance_id)?;
    let (projects, revoked, _) = library().await?;
    let mut n = 0;
    for item in read_items(&instance_id) {
        let Some(p) = projects.iter().find(|p| p.id == item.id) else { continue };
        let Some(v) = pick(p, &revoked, &inst.mc_version) else { continue };
        if v.file.sha256.eq_ignore_ascii_case(&item.sha256) {
            continue;
        }
        let was_on = is_enabled(&instance_id, &item.id);
        install_one(&instance_id, &inst.mc_version, p, &revoked).await?;
        if item_place(&item) == Place::Mod && !was_on {
            set_enabled(&instance_id, &item.id, false)?;
        }
        n += 1;
    }
    Ok(n)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Network: the library comes from GitHub, as it is, and every file it lists is on a server Vesper trusts. The
    /// mirror's copy, read the same way, points its files at the mirror. `cargo test --bin vesper library_ -- --ignored`
    #[tokio::test]
    #[ignore]
    async fn library_comes_from_github() {
        let (text, from_mirror) = fetch_text().await.unwrap();
        assert!(!from_mirror, "GitHub's index was not reachable");
        let (projects, _) = parse(&text, from_mirror).unwrap();
        let files: Vec<_> = projects.iter().flat_map(|p| p.versions.iter().map(|v| v.file.url.clone())).collect();
        println!("GitHub: {} projects, {} files", projects.len(), files.len());
        assert!(projects.len() > 300 && files.iter().all(|u| u.starts_with("https://github.com/horizon-rust/horizon-mods/releases/download/")));
        assert!(files.iter().all(|u| check_url(u).is_ok()));

        let (mirrored, _) = parse(&fetch_text_from(INDEX_URLS[1].0).await.unwrap(), true).unwrap();
        assert!(mirrored.iter().flat_map(|p| &p.versions).all(|v| v.file.url.starts_with("https://dl.playhorizon.dev/mods/releases/") && check_url(&v.file.url).is_ok()));
    }

    #[test]
    fn github_addresses_have_a_mirror() {
        assert_eq!(
            mirror("https://github.com/horizon-rust/horizon-mods/releases/download/zoom-2.0.0/zoom-2.0.0.hnmod"),
            "https://dl.playhorizon.dev/mods/releases/zoom-2.0.0/zoom-2.0.0.hnmod"
        );
        assert_eq!(mirror("https://horizon-rust.github.io/horizon-mods/icons/zoom.png?v=1"), "https://dl.playhorizon.dev/mods/pages/icons/zoom.png?v=1");
        assert_eq!(mirror("https://cdn.modrinth.com/a.png"), "https://cdn.modrinth.com/a.png");
        assert!(check_url(&mirror("https://github.com/horizon-rust/horizon-mods/releases/download/t/f.hmod")).is_ok());
        assert!(check_url("https://dl.playhorizon.dev/other/f.hmod").is_err());
    }

    #[test]
    fn a_native_mods_content_half_is_its_id_without_native() {
        assert_eq!(content_half("big_nukes_native"), Some("big_nukes"));
        assert_eq!(content_half("zoom"), None);
        assert_eq!(content_half("_native"), None);
    }
}
