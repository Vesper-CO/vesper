//! Minecraft: Bedrock Edition on Windows: finds the game the player installed from the Microsoft Store or the Xbox
//! app, starts it, and puts add-ons, packs, maps and skins from CurseForge (or a file) into its folders.
//!
//! Where the game keeps things depends on its age:
//!   since 1.21.120  %APPDATA%\Minecraft Bedrock\Users\Shared\games\com.mojang   packs, for every account
//!                   %APPDATA%\Minecraft Bedrock\Users\<account>\games\com.mojang  worlds and world templates
//!   before          %LOCALAPPDATA%\Packages\Microsoft.MinecraftUWP_8wekyb3d8bbwe\LocalState\games\com.mojang  all of it
//!
//! Files from the web are never trusted: paths can't leave the folder, and unpacking has a size limit.
use crate::{
    curseforge::{file_url, get, hit, newest, sha1_of},
    download::*,
    error::CmdResult,
    paths,
};
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::HashSet,
    fs,
    io::{Read, Write},
    path::{Component, Path, PathBuf},
    time::UNIX_EPOCH,
};
use tauri::AppHandle;

const FAMILY: &str = "Microsoft.MinecraftUWP_8wekyb3d8bbwe";
const GAME: u32 = 78022; // Bedrock on CurseForge
const MAX_UNPACKED: u64 = 6 << 30;
const MAX_FILES: usize = 300_000;
const NO_WORLDS_YET: &str = "Minecraft has no folder for your worlds yet. Open Bedrock once, sign in, close it, then try again.";

// ---------- the game ----------

/// The installed game's version as the game itself writes it: package 1.26.7101.0 is 26.71, 1.21.12201.0 is 1.21.122.
fn game_version(package: &str) -> Option<String> {
    let mut p = package.split('.').map(|n| n.parse::<u32>().ok());
    let (a, b, c) = (p.next()??, p.next()??, p.next()??);
    let patch = if c >= 100 { c / 100 } else { c };
    Some(if b >= 26 { format!("{b}.{patch}") } else { format!("{a}.{b}.{patch}") })
}

#[cfg(windows)]
fn installed_package() -> Option<String> {
    #[link(name = "kernel32")]
    extern "system" {
        fn GetPackagesByPackageFamily(family: *const u16, count: *mut u32, names: *mut *mut u16, len: *mut u32, buffer: *mut u16) -> i32;
    }
    let family: Vec<u16> = FAMILY.encode_utf16().chain([0]).collect();
    let (mut count, mut len) = (0u32, 0u32);
    // SAFETY: the first call only asks for the sizes, the second fills buffers of those sizes.
    unsafe {
        GetPackagesByPackageFamily(family.as_ptr(), &mut count, std::ptr::null_mut(), &mut len, std::ptr::null_mut());
        if count == 0 || len == 0 {
            return None;
        }
        let mut names = vec![std::ptr::null_mut::<u16>(); count as usize];
        let mut buffer = vec![0u16; len as usize];
        if GetPackagesByPackageFamily(family.as_ptr(), &mut count, names.as_mut_ptr(), &mut len, buffer.as_mut_ptr()) != 0 {
            return None;
        }
        let name = buffer.split(|c| *c == 0).next()?;
        Some(String::from_utf16_lossy(name)) // Microsoft.MinecraftUWP_1.26.7101.0_x64__8wekyb3d8bbwe
    }
}
#[cfg(not(windows))]
fn installed_package() -> Option<String> {
    None
}

/// The installed game's version, as the game shows it ("26.71"). None when the game isn't installed.
pub fn version() -> Option<String> {
    installed_package().map(|p| p.split('_').nth(1).and_then(game_version).unwrap_or_default())
}

#[tauri::command]
pub async fn bedrock_info() -> CmdResult<Value> {
    let version = tokio::task::spawn_blocking(version).await?;
    Ok(json!({ "supported": cfg!(windows), "installed": version.is_some(), "version": version }))
}

/// Start the game (Play on a Bedrock instance).
pub fn start(app: &AppHandle) -> Result<()> {
    use tauri_plugin_opener::OpenerExt;
    if installed_package().is_none() {
        return Err(anyhow!("Minecraft: Bedrock Edition isn't installed on this PC."));
    }
    app.opener().open_url("minecraft://", None::<&str>)?;
    Ok(())
}

/// The game's page in the Microsoft Store.
#[tauri::command]
pub async fn bedrock_store(app: AppHandle) -> CmdResult<()> {
    use tauri_plugin_opener::OpenerExt;
    app.opener().open_url("ms-windows-store://pdp/?ProductId=9NBLGGH2JHXJ", None::<&str>)?;
    Ok(())
}

// ---------- its folders ----------

/// The kinds of content, as the UI names them, and the game's folder for each.
const KINDS: [(&str, &str); 5] = [
    ("behavior", "behavior_packs"),
    ("resource", "resource_packs"),
    ("skin", "skin_packs"),
    ("template", "world_templates"),
    ("world", "minecraftWorlds"),
];

fn folder_of(kind: &str) -> Result<&'static str> {
    KINDS.iter().find(|(k, _)| *k == kind).map(|(_, f)| *f).ok_or_else(|| anyhow!("Unknown kind of content"))
}

/// The game's `com.mojang` folders: one for packs, and one per account for worlds (the last used account first).
#[derive(Debug, Clone, PartialEq)]
struct Homes {
    packs: PathBuf,
    worlds: Vec<PathBuf>,
}

impl Homes {
    fn find() -> Result<Self> {
        if !cfg!(windows) {
            bail!("Minecraft: Bedrock Edition only runs on Windows computers.");
        }
        let users = dirs::data_dir().map(|d| d.join("Minecraft Bedrock").join("Users"));
        let store = dirs::data_local_dir().map(|d| d.join("Packages").join(FAMILY).join("LocalState").join("games").join("com.mojang"));
        Self::of(users.as_deref(), store.as_deref()).ok_or_else(|| {
            anyhow!(if installed_package().is_some() { "Open Bedrock once so it makes its folders, then try again." } else { "Minecraft: Bedrock Edition isn't installed on this PC." })
        })
    }

    fn of(users: Option<&Path>, store: Option<&Path>) -> Option<Self> {
        let mojang = |d: &Path| d.join("games").join("com.mojang");
        if let Some(users) = users.filter(|u| mojang(&u.join("Shared")).is_dir()) {
            let mut worlds: Vec<(std::time::SystemTime, PathBuf)> = fs::read_dir(users)
                .ok()?
                .flatten()
                .filter(|e| e.file_name() != "Shared")
                .map(|e| mojang(&e.path()))
                .filter(|d| d.is_dir())
                .map(|d| (last_used(&d), d))
                .collect();
            worlds.sort_by(|a, b| b.cmp(a));
            return Some(Self { packs: mojang(&users.join("Shared")), worlds: worlds.into_iter().map(|w| w.1).collect() });
        }
        let store = store.filter(|s| s.is_dir())?;
        Some(Self { packs: store.to_owned(), worlds: vec![store.to_owned()] })
    }

    /// Where new content of a kind goes.
    fn dir(&self, kind: &str) -> Result<PathBuf> {
        let home = match kind {
            "world" | "template" => self.worlds.first().ok_or_else(|| anyhow!(NO_WORLDS_YET))?,
            _ => &self.packs,
        };
        Ok(home.join(folder_of(kind)?))
    }

    /// Everywhere content of a kind can be.
    fn dirs(&self, kind: &str) -> Vec<PathBuf> {
        let Ok(folder) = folder_of(kind) else { return vec![] };
        let mut homes = vec![self.packs.clone()];
        homes.extend(self.worlds.iter().filter(|w| **w != self.packs).cloned());
        homes.into_iter().map(|h| h.join(folder)).collect()
    }

    /// An installed thing by its kind and folder name, never anything else on the disk.
    fn locate(&self, kind: &str, folder: &str) -> Result<PathBuf> {
        paths::safe_file_name(folder)?;
        self.dirs(kind).into_iter().map(|d| d.join(folder)).find(|p| p.is_dir()).ok_or_else(|| anyhow!("It isn't in Minecraft's folders any more."))
    }
}

/// When an account's folder last changed: its options are written each time the game closes.
fn last_used(mojang: &Path) -> std::time::SystemTime {
    [mojang.to_owned(), mojang.join("minecraftpe"), mojang.join("minecraftpe").join("options.txt"), mojang.join("minecraftWorlds")]
        .iter()
        .filter_map(|p| fs::metadata(p).and_then(|m| m.modified()).ok())
        .max()
        .unwrap_or(UNIX_EPOCH)
}

// ---------- reading packs ----------

/// A pack's manifest: what kind it is and what it calls itself.
#[derive(Debug, Clone, PartialEq)]
struct Pack {
    kind: &'static str,
    name: String,
    uuid: String,
    version: String,
}

/// Bedrock's manifests may have comments and trailing commas, which JSON doesn't.
fn lenient(text: &str) -> Result<Value> {
    let text = text.trim_start_matches('\u{feff}');
    if let Ok(v) = serde_json::from_str(text) {
        return Ok(v);
    }
    let mut out = String::with_capacity(text.len());
    let mut chars = text.chars().peekable();
    let mut string = false;
    while let Some(c) = chars.next() {
        if string {
            out.push(c);
            match c {
                '\\' => out.extend(chars.next()),
                '"' => string = false,
                _ => {}
            }
            continue;
        }
        match (c, chars.peek()) {
            ('"', _) => {
                string = true;
                out.push(c);
            }
            ('/', Some('/')) => {
                for c in chars.by_ref() {
                    if c == '\n' {
                        break;
                    }
                }
            }
            ('/', Some('*')) => {
                chars.next();
                let mut last = ' ';
                for c in chars.by_ref() {
                    if last == '*' && c == '/' {
                        break;
                    }
                    last = c;
                }
            }
            ('}' | ']', _) => {
                let kept = out.trim_end().trim_end_matches(',').len();
                out.truncate(kept);
                out.push(c);
            }
            _ => out.push(c),
        }
    }
    Ok(serde_json::from_str(&out)?)
}

/// Text without Minecraft's formatting codes (§a) and its own picture characters.
fn plain(s: &str) -> String {
    let mut out = String::new();
    let mut chars = s.chars();
    while let Some(c) = chars.next() {
        if c == '§' {
            chars.next();
        } else if !c.is_control() && !('\u{e000}'..='\u{f8ff}').contains(&c) {
            out.push(c);
        }
    }
    out.trim().to_string()
}

/// `pack.name` and the like are looked up in the pack's own English texts; nothing when it has none for it.
fn worded(dir: &Path, s: &str) -> String {
    if s.contains(' ') || !s.contains('.') {
        return plain(s);
    }
    let lang = fs::read(dir.join("texts").join("en_US.lang")).unwrap_or_default();
    let lang = String::from_utf8_lossy(&lang);
    let found = lang.lines().find_map(|l| l.trim_start_matches('\u{feff}').strip_prefix(s)?.strip_prefix('='));
    match found {
        Some(v) => plain(v.split("\t#").next().unwrap_or(v)),
        None if s.starts_with("pack.") => String::new(),
        None => plain(s),
    }
}

fn read_pack(dir: &Path) -> Option<Pack> {
    let file = dir.join("manifest.json");
    if fs::metadata(&file).ok()?.len() > 4 << 20 {
        return None;
    }
    let m = lenient(&String::from_utf8_lossy(&fs::read(file).ok()?)).ok()?;
    let types: Vec<&str> = m["modules"].as_array()?.iter().filter_map(|x| x["type"].as_str()).collect();
    let kind = if types.contains(&"world_template") {
        "template"
    } else if types.contains(&"skin_pack") {
        "skin"
    } else if types.contains(&"resources") {
        "resource"
    } else if types.iter().any(|t| ["data", "script", "client_data", "javascript"].contains(t)) {
        "behavior"
    } else {
        return None;
    };
    let h = &m["header"];
    let version = match &h["version"] {
        Value::Array(v) => v.iter().map(|n| n.to_string()).collect::<Vec<_>>().join("."),
        Value::String(s) => s.clone(),
        _ => String::new(),
    };
    let name = worded(dir, h["name"].as_str().unwrap_or(""));
    Some(Pack { kind, name, uuid: h["uuid"].as_str()?.to_ascii_lowercase(), version })
}

fn world_name(dir: &Path) -> String {
    fs::read(dir.join("levelname.txt")).map(|b| plain(&String::from_utf8_lossy(&b))).unwrap_or_default()
}

// ---------- unpacking ----------

/// Unpacks an archive into `to`, counting against `left` (bytes, files).
fn unpack(archive: &Path, to: &Path, left: &mut (u64, usize)) -> Result<()> {
    let mut z = zip::ZipArchive::new(fs::File::open(archive)?).map_err(|_| anyhow!("The file is damaged, or it isn't a Minecraft pack or world."))?;
    for i in 0..z.len() {
        let mut e = z.by_index(i)?;
        let rel = e.enclosed_name().filter(|p| p.components().all(|c| matches!(c, Component::Normal(n) if !n.to_string_lossy().contains(':'))));
        let Some(rel) = rel.filter(|p| !p.as_os_str().is_empty()) else { continue };
        let out = to.join(rel);
        if e.is_dir() {
            fs::create_dir_all(&out)?;
            continue;
        }
        left.1 = left.1.checked_sub(1).ok_or_else(|| anyhow!("The file has too many files in it."))?;
        if let Some(dir) = out.parent() {
            fs::create_dir_all(dir)?;
        }
        let n = std::io::copy(&mut (&mut e).take(left.0 + 1), &mut fs::File::create(&out)?)?;
        left.0 = left.0.checked_sub(n).ok_or_else(|| anyhow!("The file unpacks to more than Vesper allows (6 GB)."))?;
    }
    Ok(())
}

/// Something to install: its kind, name, pack identity and unpacked folder.
struct Found {
    kind: &'static str,
    name: String,
    uuid: Option<String>,
    dir: PathBuf,
}

/// Every world and pack in a folder. Add-ons often hold more archives, which are unpacked too (three deep at most).
fn find(dir: &Path, depth: usize, left: &mut (u64, usize), out: &mut Vec<Found>) -> Result<()> {
    let pack = read_pack(dir);
    if dir.join("level.dat").is_file() {
        // A world or a template, with its own packs inside.
        let (kind, uuid) = match &pack {
            Some(p) if p.kind == "template" => ("template", Some(p.uuid.clone())),
            _ => ("world", None),
        };
        let name = Some(world_name(dir)).filter(|n| !n.is_empty()).or(pack.map(|p| p.name)).unwrap_or_default();
        out.push(Found { kind, name, uuid, dir: dir.to_owned() });
        return Ok(());
    }
    if let Some(p) = pack {
        out.push(Found { kind: p.kind, name: p.name, uuid: Some(p.uuid), dir: dir.to_owned() });
        return Ok(());
    }
    if depth >= 8 {
        return Ok(());
    }
    let mut entries: Vec<PathBuf> = fs::read_dir(dir)?.flatten().map(|e| e.path()).collect();
    entries.sort();
    for p in entries {
        if p.is_dir() {
            if p.file_name().map_or(true, |n| n != "__MACOSX") {
                find(&p, depth + 1, left, out)?;
            }
            continue;
        }
        let ext = p.extension().map(|x| x.to_string_lossy().to_ascii_lowercase()).unwrap_or_default();
        if ["mcpack", "mcaddon", "mcworld", "mctemplate", "zip"].contains(&ext.as_str()) && depth < 6 {
            let mut inner = p.clone().into_os_string();
            inner.push(".unpacked");
            let inner = PathBuf::from(inner);
            fs::create_dir_all(&inner)?;
            unpack(&p, &inner, left)?;
            // an archive in an archive counts for more, so three of them is the end
            find(&inner, depth + 2, left, out)?;
        }
    }
    Ok(())
}

/// A folder name like the game's own: ten letters and digits at most, since its paths get long.
fn folder_name(dir: &Path, name: &str) -> PathBuf {
    let short: String = name.chars().filter(char::is_ascii_alphanumeric).take(10).collect();
    let short = if short.is_empty() { "Pack".to_string() } else { short };
    let reserved = ["con", "prn", "aux", "nul"].contains(&short.to_ascii_lowercase().as_str())
        || (short.len() == 4 && ["com", "lpt"].contains(&short[..3].to_ascii_lowercase().as_str()));
    let short = if reserved { format!("{short}Pack") } else { short };
    (1..).map(|i| dir.join(if i == 1 { short.clone() } else { format!("{short}{i}") })).find(|p| !p.exists()).unwrap()
}

fn copy_tree(from: &Path, to: &Path) -> Result<()> {
    fs::create_dir_all(to)?;
    for e in fs::read_dir(from)? {
        let e = e?;
        let dest = to.join(e.file_name());
        if e.file_type()?.is_dir() {
            copy_tree(&e.path(), &dest)?;
        } else {
            fs::copy(e.path(), &dest)?;
        }
    }
    Ok(())
}

/// Moves a folder, by copying when it's on another drive. Nothing is left at `to` when it fails.
fn move_tree(from: &Path, to: &Path) -> Result<()> {
    if fs::rename(from, to).is_ok() {
        return Ok(());
    }
    if let Err(e) = copy_tree(from, to) {
        let _ = fs::remove_dir_all(to);
        return Err(e);
    }
    let _ = fs::remove_dir_all(from);
    Ok(())
}

/// What was installed, for the message and Vesper's list.
#[derive(Serialize, Clone, Debug, PartialEq)]
pub struct Placed {
    kind: String,
    name: String,
    folder: String,
    replaced: bool,
}

/// Unpacks a file next to where it will live and moves what's in it into the game. A pack that is there already is
/// replaced; a world never is.
fn install(homes: &Homes, archive: &Path, title: &str, work: &Path) -> Result<Vec<Placed>> {
    let mut left = (MAX_UNPACKED, MAX_FILES);
    unpack(archive, work, &mut left)?;
    let mut found = vec![];
    find(work, 0, &mut left, &mut found)?;
    let mut seen = HashSet::new();
    found.retain(|f| f.uuid.is_none() || seen.insert((f.kind, f.uuid.clone())));
    if found.is_empty() {
        bail!("There is no Bedrock pack or world in this file.");
    }
    // All of it must have a place before any of it is moved.
    for f in &found {
        homes.dir(f.kind)?;
    }
    let mut out = vec![];
    for f in found {
        let name = if f.name.is_empty() { title.to_string() } else { f.name };
        let dir = homes.dir(f.kind)?;
        fs::create_dir_all(&dir)?;
        let old = f.uuid.as_deref().and_then(|uuid| {
            homes.dirs(f.kind).iter().filter_map(|d| fs::read_dir(d).ok()).flatten().flatten().map(|e| e.path()).find(|p| read_pack(p).is_some_and(|k| k.uuid == uuid))
        });
        let to = match &old {
            Some(old) => {
                let aside = work.join(format!("old-{}", out.len()));
                move_aside(old, &aside)?;
                if let Err(e) = move_tree(&f.dir, old) {
                    let _ = move_tree(&aside, old);
                    return Err(e);
                }
                old.clone()
            }
            None => {
                let to = folder_name(&dir, &name);
                move_tree(&f.dir, &to)?;
                to
            }
        };
        let folder = to.file_name().map(|n| n.to_string_lossy().into_owned()).unwrap_or_default();
        out.push(Placed { kind: f.kind.into(), name, folder, replaced: old.is_some() });
    }
    Ok(out)
}

/// The installed copy steps aside for the new one. The game holds on to packs in use.
fn move_aside(old: &Path, aside: &Path) -> Result<()> {
    if fs::rename(old, aside).is_ok() {
        return Ok(());
    }
    copy_tree(old, aside)?;
    if fs::remove_dir_all(old).is_err() {
        // some of it may be gone: put all of it back
        let _ = copy_tree(aside, old);
        bail!("Minecraft is using this pack. Close the game and try again.");
    }
    Ok(())
}

/// A folder of Vesper's to unpack in, gone when dropped.
struct Work(PathBuf);
impl Work {
    fn new() -> Result<Self> {
        let p = paths::tmp().join(format!("bedrock-{}", uuid::Uuid::new_v4().simple()));
        fs::create_dir_all(&p)?;
        Ok(Self(p))
    }
}
impl Drop for Work {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

async fn install_file(archive: PathBuf, title: String) -> Result<Vec<Placed>> {
    tokio::task::spawn_blocking(move || {
        let homes = Homes::find()?;
        let work = Work::new()?;
        install(&homes, &archive, &title, &work.0)
    })
    .await?
}

// ---------- what Vesper installed ----------

/// A project from CurseForge and the folders it went into, so the list can show its picture and updates work.
#[derive(Serialize, Deserialize, Clone, Debug)]
struct Record {
    project_id: u64,
    file_id: u64,
    title: String,
    icon: String,
    /// kind and folder name
    parts: Vec<(String, String)>,
}

fn records_file() -> PathBuf {
    paths::root().join("bedrock.json")
}
fn read_records() -> Vec<Record> {
    fs::read(records_file()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default()
}
fn write_records(r: &[Record]) -> Result<()> {
    Ok(fs::write(records_file(), serde_json::to_vec_pretty(r)?)?)
}

/// The record of a new install; what it replaced leaves the older ones.
fn remember(mut all: Vec<Record>, new: Record) -> Vec<Record> {
    for r in &mut all {
        r.parts.retain(|p| !new.parts.contains(p));
    }
    // a map installed twice is two worlds: the older one keeps its record, only updates look at the newest
    all.retain(|r| !r.parts.is_empty());
    all.push(new);
    all
}

// ---------- CurseForge ----------

fn class_id(kind: &str) -> Result<u32> {
    Ok(match kind {
        "addon" => 4984,
        "texture" | "vibrant" => 6929,
        "map" => 6913,
        "skin" => 6925,
        "script" => 6940,
        other => bail!("CurseForge has no '{other}' section for Bedrock"),
    })
}

#[tauri::command]
pub async fn bedrock_categories(kind: String) -> CmdResult<Vec<Value>> {
    let r = get("/categories", &[("gameId", GAME.to_string()), ("classId", class_id(&kind)?.to_string())]).await?;
    let mut v: Vec<Value> = r["data"].as_array().into_iter().flatten().filter(|c| c["isClass"] != true).map(|c| json!({ "id": c["id"].as_u64().unwrap_or(0).to_string(), "name": c["name"] })).collect();
    v.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
    Ok(v)
}

#[tauri::command]
pub async fn bedrock_search(query: String, kind: String, category: Option<String>, sort: String, offset: u32) -> CmdResult<Value> {
    let mut text = query.trim().to_string();
    if kind == "vibrant" {
        text = format!("vibrant visuals {text}").trim().to_string(); // it has no section of its own
    }
    let field = match sort.as_str() {
        "downloads" => 6,
        "newest" => 11,
        "updated" => 3,
        "name" => 4,
        _ => 2, // popularity
    };
    let mut q: Vec<(&str, String)> = vec![
        ("gameId", GAME.to_string()),
        ("classId", class_id(&kind)?.to_string()),
        ("pageSize", "20".into()),
        ("index", offset.to_string()),
        ("sortField", field.to_string()),
        ("sortOrder", if field == 4 { "asc" } else { "desc" }.into()),
    ];
    if !text.is_empty() {
        q.push(("searchFilter", text));
    }
    if let Some(c) = category.filter(|c| !c.is_empty()) {
        q.push(("categoryId", c));
    }
    let r = get("/mods/search", &q).await?;
    let hits: Vec<Value> = r["data"].as_array().into_iter().flatten().map(hit).collect();
    // CurseForge pages no further than 10,000 results.
    Ok(json!({ "hits": hits, "total_hits": r["pagination"]["totalCount"].as_u64().unwrap_or(0).min(10_000) }))
}

/// The file to install: the newest one, and for a map the newest that is a world (some also list add-ons it uses).
fn pick(project: &Value, files: &Value) -> Result<Value> {
    let files = files["data"].as_array().cloned().unwrap_or_default();
    let world = |f: &Value| f["fileName"].as_str().is_some_and(|n| [".mcworld", ".mctemplate"].iter().any(|e| n.to_ascii_lowercase().ends_with(e)));
    let worlds = if project["classId"] == 6913 { files.iter().filter(|f| world(f)).cloned().collect() } else { vec![] };
    newest(worlds).or_else(|| newest(files)).ok_or_else(|| anyhow!("This project has no files."))
}

/// Downloads a project's file (the newest unless named), and first the projects it says it needs.
async fn install_project(app: &AppHandle, id: u64, file_id: Option<u64>) -> Result<Vec<Placed>> {
    let (mut todo, mut order, mut seen) = (vec![(id, file_id)], vec![], HashSet::from([id]));
    while let Some((id, file_id)) = todo.pop() {
        let m = get(&format!("/mods/{id}"), &[]).await?["data"].clone();
        if m["gameId"].as_u64() != Some(GAME.into()) {
            bail!("This isn't Bedrock content.");
        }
        let file = match file_id {
            Some(f) => get(&format!("/mods/{id}/files/{f}"), &[]).await?["data"].clone(),
            None => pick(&m, &get(&format!("/mods/{id}/files"), &[("pageSize", "50".to_string())]).await?)?,
        };
        let have = read_records();
        for d in file["dependencies"].as_array().into_iter().flatten().filter(|d| d["relationType"] == 3) {
            if let Some(dep) = d["modId"].as_u64().filter(|d| !have.iter().any(|r| r.project_id == *d)) {
                if seen.len() < 20 && seen.insert(dep) {
                    todo.push((dep, None));
                }
            }
        }
        order.push((m, file));
    }
    let mut placed = vec![];
    for (m, file) in order.into_iter().rev() {
        let title = m["name"].as_str().unwrap_or("Pack").to_string();
        let url = file_url(&m, &file).map_err(|_| anyhow!("The author of {title} doesn't let other apps download it. Get it on CurseForge, then use Add a file."))?;
        let work = Work::new()?;
        let path = work.0.join("download.zip");
        download_all(app, &format!("Installing {title}"), vec![Job { url, path: path.clone(), sha1: sha1_of(&file), size: file["fileLength"].as_u64() }]).await?;
        let new = install_file(path, title.clone()).await.with_context(|| format!("{title} couldn't be installed"))?;
        let record = Record {
            project_id: m["id"].as_u64().unwrap_or(0),
            file_id: file["id"].as_u64().unwrap_or(0),
            title,
            icon: m["logo"]["thumbnailUrl"].as_str().unwrap_or("").into(),
            parts: new.iter().map(|p| (p.kind.clone(), p.folder.clone())).collect(),
        };
        write_records(&remember(read_records(), record))?;
        placed.extend(new);
    }
    Ok(placed)
}

#[tauri::command]
pub async fn bedrock_install(app: AppHandle, project_id: String, file_id: Option<u64>) -> CmdResult<Vec<Placed>> {
    Homes::find()?; // before a long download
    Ok(install_project(&app, project_id.parse()?, file_id).await?)
}

/// A .mcpack, .mcaddon, .mcworld or .mctemplate the player has.
#[tauri::command]
pub async fn bedrock_import(path: String) -> CmdResult<Vec<Placed>> {
    let path = PathBuf::from(path);
    let title = path.file_stem().map(|s| s.to_string_lossy().into_owned()).unwrap_or_default();
    Ok(install_file(path, title).await?)
}

/// Newer files for the packs Vesper installed. Worlds are left alone: they're the player's now.
#[tauri::command]
pub async fn bedrock_update_all(app: AppHandle) -> CmdResult<usize> {
    let homes = Homes::find()?;
    let mut updated = 0;
    for r in read_records() {
        let packs = r.parts.iter().all(|(kind, _)| kind != "world" && kind != "template");
        if !packs || !r.parts.iter().any(|(kind, folder)| homes.locate(kind, folder).is_ok()) {
            continue;
        }
        let Ok(files) = get(&format!("/mods/{}/files", r.project_id), &[("pageSize", "50".to_string())]).await else { continue };
        let latest = newest(files["data"].as_array().cloned().unwrap_or_default()).and_then(|f| f["id"].as_u64());
        if let Some(latest) = latest.filter(|l| *l > r.file_id) {
            install_project(&app, r.project_id, Some(latest)).await?;
            updated += 1;
        }
    }
    Ok(updated)
}

// ---------- installed content ----------

/// The picture a pack or world carries, as a data: address. `room` is how many bytes of pictures the list may still take.
fn own_icon(dir: &Path, room: &mut u64) -> Option<String> {
    use base64::Engine;
    let (file, len) = ["pack_icon.png", "pack_icon.jpg", "world_icon.jpeg", "world_icon.jpg", "world_icon.png"].iter()
        .map(|n| dir.join(n)).find_map(|p| fs::metadata(&p).ok().filter(|m| m.is_file()).map(|m| (p, m.len())))?;
    if len == 0 || len > 2 << 20 || len > *room {
        return None;
    }
    *room -= len;
    let kind = if file.extension().is_some_and(|e| e == "png") { "png" } else { "jpeg" };
    Some(format!("data:image/{kind};base64,{}", base64::engine::general_purpose::STANDARD.encode(fs::read(file).ok()?)))
}

fn list(homes: &Homes, records: &[Record]) -> Vec<Value> {
    let mut out = vec![];
    let mut room = 24 << 20;
    for (kind, _) in KINDS {
        for dir in homes.dirs(kind) {
            for e in fs::read_dir(dir).into_iter().flatten().flatten().filter(|e| e.path().is_dir()) {
                let (path, folder) = (e.path(), e.file_name().to_string_lossy().into_owned());
                let pack = read_pack(&path);
                let world = path.join("level.dat").is_file();
                if pack.is_none() && !world {
                    continue; // left over, or not the game's
                }
                let record = records.iter().rev().find(|r| r.parts.iter().any(|(k, f)| k == kind && *f == folder));
                let named = if kind == "world" { world_name(&path) } else { pack.as_ref().map(|p| p.name.clone()).unwrap_or_default() };
                let changed = [path.join("level.dat"), path.clone()].iter().find_map(|p| fs::metadata(p).and_then(|m| m.modified()).ok());
                out.push(json!({
                    "kind": kind,
                    "folder": folder,
                    "title": if named.is_empty() { record.map(|r| r.title.clone()).unwrap_or(folder.clone()) } else { named },
                    "version": pack.map(|p| p.version).filter(|_| kind != "world").unwrap_or_default(),
                    "icon": record.map(|r| r.icon.clone()).filter(|i| !i.is_empty()).or_else(|| own_icon(&path, &mut room)).unwrap_or_default(),
                    "project": record.map(|r| r.title.clone()).unwrap_or_default(),
                    "changed": changed.and_then(|t| t.duration_since(UNIX_EPOCH).ok()).map(|d| d.as_secs()).unwrap_or(0),
                }));
            }
        }
    }
    // worlds by when they were last played, the rest by name
    out.sort_by_key(|v| {
        let world = v["kind"] == "world";
        (!world, if world { u64::MAX - v["changed"].as_u64().unwrap_or(0) } else { 0 }, v["title"].as_str().unwrap_or("").to_lowercase())
    });
    out
}

#[tauri::command]
pub async fn bedrock_installed() -> CmdResult<Vec<Value>> {
    Ok(tokio::task::spawn_blocking(|| -> Result<Vec<Value>> { Ok(list(&Homes::find()?, &read_records())) }).await??)
}

/// Into the Recycle Bin, so a world removed by mistake can come back.
#[cfg(windows)]
fn recycle(path: &Path) -> Result<()> {
    use std::os::windows::ffi::OsStrExt;
    #[repr(C)]
    struct FileOp {
        hwnd: *mut std::ffi::c_void,
        func: u32,
        from: *const u16,
        to: *const u16,
        flags: u16,
        aborted: i32,
        mappings: *mut std::ffi::c_void,
        title: *const u16,
    }
    #[link(name = "shell32")]
    extern "system" {
        fn SHFileOperationW(op: *mut FileOp) -> i32;
    }
    const DELETE: u32 = 3;
    // no progress window, no question, no error box, undoable; but Windows still asks when the bin can't take it
    const FLAGS: u16 = 0x0004 | 0x0010 | 0x0400 | 0x0040 | 0x4000;
    let from: Vec<u16> = path.as_os_str().encode_wide().chain([0, 0]).collect();
    let mut op = FileOp { hwnd: std::ptr::null_mut(), func: DELETE, from: from.as_ptr(), to: std::ptr::null(), flags: FLAGS, aborted: 0, mappings: std::ptr::null_mut(), title: std::ptr::null() };
    // SAFETY: the struct is the documented one and `from` ends with two zeros and outlives the call.
    let r = unsafe { SHFileOperationW(&mut op) };
    if op.aborted != 0 {
        bail!("Nothing was removed.");
    }
    if r != 0 || path.exists() {
        bail!("Windows couldn't move it to the Recycle Bin. Close Minecraft and try again.");
    }
    Ok(())
}
#[cfg(not(windows))]
fn recycle(_: &Path) -> Result<()> {
    bail!("Minecraft: Bedrock Edition only runs on Windows computers.")
}

#[tauri::command]
pub async fn bedrock_remove(kind: String, folder: String) -> CmdResult<()> {
    let part = (kind.clone(), folder.clone());
    tokio::task::spawn_blocking(move || recycle(&Homes::find()?.locate(&kind, &folder)?)).await??;
    let mut all = read_records();
    for r in &mut all {
        r.parts.retain(|p| *p != part);
    }
    all.retain(|r| !r.parts.is_empty());
    write_records(&all)?;
    Ok(())
}

/// A world as a .mcworld, which any Bedrock opens.
fn export(world: &Path, to: &Path) -> Result<()> {
    fn add(z: &mut zip::ZipWriter<fs::File>, dir: &Path, prefix: &str) -> Result<()> {
        let options = zip::write::SimpleFileOptions::default().large_file(true);
        for e in fs::read_dir(dir)? {
            let e = e?;
            let name = format!("{prefix}{}", e.file_name().to_string_lossy());
            if e.file_type()?.is_dir() {
                add(z, &e.path(), &format!("{name}/"))?;
            } else {
                let mut f = fs::File::open(e.path()).context("Minecraft is using this world. Close the game and try again")?;
                z.start_file(name, options)?;
                std::io::copy(&mut f, z).context("Minecraft is using this world. Close the game and try again")?;
            }
        }
        Ok(())
    }
    let part = to.with_extension("part");
    let result = (|| {
        let mut z = zip::ZipWriter::new(fs::File::create(&part)?);
        add(&mut z, world, "")?;
        z.finish()?.flush()?;
        Ok(fs::rename(&part, to)?)
    })();
    if result.is_err() {
        let _ = fs::remove_file(&part);
    }
    result
}

fn backups() -> PathBuf {
    paths::root().join("bedrock-backups")
}

/// Backs a world up into Vesper's folder; the file's name.
#[tauri::command]
pub async fn bedrock_backup(folder: String) -> CmdResult<String> {
    Ok(tokio::task::spawn_blocking(move || -> Result<String> {
        let world = Homes::find()?.locate("world", &folder)?;
        let name: String = world_name(&world).chars().map(|c| if "\\/:*?\"<>|".contains(c) { '_' } else { c }).take(60).collect();
        let name = name.trim_matches(|c: char| c == '.' || c.is_whitespace()).to_string();
        let name = if name.is_empty() { "World".to_string() } else { name };
        let dir = backups();
        fs::create_dir_all(&dir)?;
        let file = (1..).map(|i| format!("{name} backup {i}.mcworld")).find(|f| !dir.join(f).exists()).unwrap();
        export(&world, &dir.join(&file))?;
        Ok(file)
    })
    .await??)
}

/// Opens one of the game's folders, or Vesper's backups.
#[tauri::command]
pub async fn bedrock_open_folder(app: AppHandle, kind: String) -> CmdResult<()> {
    use tauri_plugin_opener::OpenerExt;
    let dir = match kind.as_str() {
        "backups" => backups(),
        "" => Homes::find()?.packs,
        k => Homes::find()?.dir(k)?,
    };
    fs::create_dir_all(&dir)?;
    app.opener().open_path(dir.to_string_lossy().to_string(), None::<&str>)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Dir(PathBuf);
    impl Dir {
        fn new(name: &str) -> Self {
            let p = std::env::temp_dir().join(format!("vesper-bedrock-{name}-{}", uuid::Uuid::new_v4().simple()));
            fs::create_dir_all(&p).unwrap();
            Self(p)
        }
        /// The new layout, with an account that has been used.
        fn homes(&self) -> Homes {
            let users = self.0.join("Users");
            for u in ["Shared", "111"] {
                fs::create_dir_all(users.join(u).join("games/com.mojang")).unwrap();
            }
            Homes::of(Some(&users), None).unwrap()
        }
        fn zip(&self, name: &str, files: &[(&str, &[u8])]) -> PathBuf {
            let p = self.0.join(name);
            fs::write(&p, zipped(files)).unwrap();
            p
        }
        fn install(&self, homes: &Homes, archive: &Path) -> Result<Vec<Placed>> {
            let work = self.0.join(format!("work-{}", uuid::Uuid::new_v4().simple()));
            fs::create_dir_all(&work).unwrap();
            install(homes, archive, "Some title", &work)
        }
    }
    impl Drop for Dir {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn zipped(files: &[(&str, &[u8])]) -> Vec<u8> {
        let mut z = zip::ZipWriter::new(std::io::Cursor::new(vec![]));
        for (name, data) in files {
            z.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            z.write_all(data).unwrap();
        }
        z.finish().unwrap().into_inner()
    }

    fn manifest(name: &str, kind: &str, uuid: &str, version: &str) -> Vec<u8> {
        format!("{{ // a comment\n \"format_version\": 2, \"header\": {{ \"name\": \"{name}\", \"uuid\": \"{uuid}\", \"version\": [{version}], }}, /* and */ \"modules\": [ {{ \"type\": \"{kind}\", \"uuid\": \"m\" }}, ] }}").into_bytes()
    }

    #[test]
    fn versions_read_as_the_game_shows_them() {
        assert_eq!(game_version("1.26.7101.0").as_deref(), Some("26.71"));
        assert_eq!(game_version("1.21.12201.0").as_deref(), Some("1.21.122"));
        assert_eq!(game_version("1.21.8.0").as_deref(), Some("1.21.8"));
        assert_eq!(game_version("x"), None);
    }

    #[test]
    fn manifests_with_comments_are_read() {
        let v = lenient("\u{feff}{ \"a\": \"http://x, ]\", // c\n \"b\": [1, 2,], /* x */ }").unwrap();
        assert_eq!(v, json!({ "a": "http://x, ]", "b": [1, 2] }));
    }

    #[test]
    fn an_addon_goes_into_both_pack_folders() {
        let d = Dir::new("addon");
        let homes = d.homes();
        let inner = zipped(&[("manifest.json", &manifest("§aCool RP", "resources", "R", "1,0,0")), ("textures/a.png", b"png")]);
        let addon = d.zip("a.mcaddon", &[("Cool BP/manifest.json", &manifest("Cool BP", "data", "B", "1,0,0")), ("Cool BP/scripts/main.js", b"js"), ("Cool RP.mcpack", &inner)]);
        let placed = d.install(&homes, &addon).unwrap();
        assert_eq!(placed.iter().map(|p| (p.kind.as_str(), p.name.as_str(), p.folder.as_str())).collect::<Vec<_>>(), [("behavior", "Cool BP", "CoolBP"), ("resource", "Cool RP", "CoolRP")]);
        assert!(homes.packs.join("behavior_packs/CoolBP/scripts/main.js").is_file());
        assert!(homes.packs.join("resource_packs/CoolRP/textures/a.png").is_file());
        let listed = list(&homes, &[]);
        assert_eq!(listed.len(), 2);
        assert_eq!(listed[0]["title"], "Cool BP");
        assert_eq!(listed[0]["version"], "1.0.0");
    }

    #[test]
    fn a_newer_pack_replaces_the_old_one() {
        let d = Dir::new("update");
        let homes = d.homes();
        d.install(&homes, &d.zip("1.mcpack", &[("manifest.json", &manifest("Pack", "resources", "U", "1,0,0")), ("old.txt", b"1")])).unwrap();
        let placed = d.install(&homes, &d.zip("2.mcpack", &[("P/manifest.json", &manifest("Pack two", "resources", "u", "2,0,0")), ("P/new.txt", b"2")])).unwrap();
        assert!(placed[0].replaced && placed[0].folder == "Pack");
        let dir = homes.packs.join("resource_packs");
        assert_eq!(fs::read_dir(&dir).unwrap().count(), 1);
        assert!(dir.join("Pack/new.txt").is_file() && !dir.join("Pack/old.txt").exists());
    }

    #[test]
    fn a_world_goes_to_the_account_and_never_over_another() {
        let d = Dir::new("world");
        let homes = d.homes();
        let world = d.zip("w.mcworld", &[("level.dat", b"x"), ("levelname.txt", b"My World"), ("db/CURRENT", b"c"), ("resource_packs/r/manifest.json", &manifest("Inner", "resources", "I", "1"))]);
        let a = d.install(&homes, &world).unwrap();
        let b = d.install(&homes, &world).unwrap();
        assert_eq!((a[0].folder.as_str(), b[0].folder.as_str(), b.len()), ("MyWorld", "MyWorld2", 1));
        let worlds = homes.worlds[0].join("minecraftWorlds");
        assert!(worlds.ends_with("111/games/com.mojang/minecraftWorlds") && worlds.join("MyWorld2/db/CURRENT").is_file());
        // and back out as a file that installs again
        let out = d.0.join("backup.mcworld");
        export(&worlds.join("MyWorld"), &out).unwrap();
        assert_eq!(d.install(&homes, &out).unwrap()[0].folder, "MyWorld3");
    }

    #[test]
    fn worlds_wait_for_an_account_and_nothing_is_half_installed() {
        let d = Dir::new("noaccount");
        let homes = Homes { worlds: vec![], ..d.homes() };
        let both = d.zip("b.zip", &[("a/manifest.json", &manifest("P", "resources", "P", "1")), ("w/level.dat", b"x")]);
        assert_eq!(d.install(&homes, &both).unwrap_err().to_string(), NO_WORLDS_YET);
        assert!(!homes.packs.join("resource_packs").exists());
    }

    #[test]
    fn bad_files_are_refused() {
        let d = Dir::new("bad");
        let homes = d.homes();
        let evil = d.zip("e.mcpack", &[("manifest.json", &manifest("E", "resources", "E", "1")), ("../../escaped.txt", b"x"), ("C:/escaped.txt", b"x"), ("a.txt:stream", b"x")]);
        d.install(&homes, &evil).unwrap();
        assert!(!d.0.join("escaped.txt").exists() && !d.0.parent().unwrap().join("escaped.txt").exists());
        assert_eq!(fs::read_dir(homes.packs.join("resource_packs/E")).unwrap().count(), 1);
        assert!(d.install(&homes, &d.zip("n.zip", &[("readme.txt", b"x")])).is_err());
        fs::write(d.0.join("x.mcpack"), b"not a zip").unwrap();
        assert!(d.install(&homes, &d.0.join("x.mcpack")).is_err());
        let work = d.0.join("small");
        assert!(unpack(&d.zip("big.zip", &[("a", &[0; 5000])]), &work, &mut (4999, 10)).is_err());
        assert!(homes.locate("world", "..").is_err() && homes.locate("resource", "E/../..").is_err() && homes.locate("nope", "E").is_err());
    }

    #[test]
    fn both_layouts_are_found() {
        let d = Dir::new("layout");
        let store = d.0.join("store");
        assert_eq!(Homes::of(Some(&d.0.join("none")), Some(&store)), None);
        fs::create_dir_all(&store).unwrap();
        let old = Homes::of(Some(&d.0.join("none")), Some(&store)).unwrap();
        assert_eq!((old.dir("world").unwrap(), old.dirs("world").len()), (store.join("minecraftWorlds"), 1));
        let new = d.homes();
        assert!(new.dir("skin").unwrap().ends_with("Shared/games/com.mojang/skin_packs"));
        assert_eq!(new.dirs("world").len(), 2);
    }

    #[test]
    fn names_make_safe_folders() {
        let d = Dir::new("names");
        let n = |s: &str| folder_name(&d.0, s).file_name().unwrap().to_string_lossy().into_owned();
        assert_eq!((n("Prizma Visuals Legacy"), n("日本"), n("Con"), n("com1")), ("PrizmaVisu".into(), "Pack".into(), "ConPack".into(), "com1Pack".into()));
    }

    #[test]
    fn a_map_installs_its_world() {
        let f = |id: u32, name: &str, day: &str| json!({ "id": id, "fileName": name, "fileDate": day, "releaseType": 1 });
        let files = json!({ "data": [f(1, "a.mcworld", "2026-01-01"), f(2, "b.MCWORLD", "2026-01-02"), f(3, "needs.mcaddon", "2026-01-03")] });
        assert_eq!(pick(&json!({ "classId": 6913 }), &files).unwrap()["id"], 2);
        assert_eq!(pick(&json!({ "classId": 4984 }), &files).unwrap()["id"], 3);
        assert!(pick(&json!({ "classId": 6913 }), &json!({ "data": [] })).is_err());
    }

    #[test]
    fn a_reinstall_moves_the_record() {
        let r = |id, parts: &[&str]| Record { project_id: id, file_id: 1, title: String::new(), icon: String::new(), parts: parts.iter().map(|p| ("resource".into(), p.to_string())).collect() };
        let all = remember(vec![r(1, &["A"]), r(2, &["B", "C"])], r(1, &["A", "B"]));
        assert_eq!(all.iter().map(|r| (r.project_id, r.parts.len())).collect::<Vec<_>>(), [(2, 1), (1, 2)]);
    }

    #[cfg(windows)]
    #[test]
    fn removing_goes_through_the_recycle_bin() {
        let d = Dir::new("recycle");
        let p = d.0.join("vesper test, safe to delete");
        fs::create_dir_all(&p).unwrap();
        fs::write(p.join("a.txt"), b"x").unwrap();
        recycle(&p).unwrap();
        assert!(!p.exists());
    }

    /// The game on this computer, looked at and never changed.
    /// `cargo test --bin vesper bedrock_real -- --ignored --nocapture`
    #[test]
    #[ignore]
    fn bedrock_real_game() {
        println!("package: {:?}", installed_package());
        let homes = Homes::find().unwrap();
        println!("accounts with worlds: {}", homes.worlds.len());
        for v in list(&homes, &[]) {
            println!("{} {} {}", v["kind"], v["title"], v["version"]);
        }
    }

    /// Real downloads from CurseForge, into a temporary folder.
    /// `cargo test --bin vesper bedrock_downloads -- --ignored --nocapture`
    #[tokio::test]
    #[ignore]
    async fn bedrock_downloads() {
        let d = Dir::new("real");
        let homes = d.homes();
        for kind in ["addon", "texture", "vibrant", "map", "skin", "script"] {
            let r = bedrock_search(String::new(), kind.into(), None, "popularity".into(), 0).await.unwrap_or_else(|e| panic!("{}", e.0));
            println!("{kind}: {} results, {} categories", r["total_hits"], bedrock_categories(kind.into()).await.unwrap_or_else(|e| panic!("{}", e.0)).len());
            for h in r["hits"].as_array().unwrap().iter().take(4) {
                let id = h["project_id"].as_str().unwrap();
                let m = get(&format!("/mods/{id}"), &[]).await.unwrap()["data"].clone();
                let files = get(&format!("/mods/{id}/files"), &[]).await.unwrap();
                let Ok(f) = pick(&m, &files) else { continue };
                if f["fileLength"].as_u64().unwrap() > 60 << 20 {
                    println!("  {} skipped, {} MB", h["title"], f["fileLength"].as_u64().unwrap() >> 20);
                    continue;
                }
                let Ok(url) = file_url(&m, &f) else { println!("  {} blocked", h["title"]); continue };
                let path = d.0.join(format!("{id}.zip"));
                download_one(&Job { url, path: path.clone(), sha1: sha1_of(&f), size: None }).await.unwrap();
                match d.install(&homes, &path) {
                    Ok(p) => println!("  {} -> {:?}", h["title"], p.iter().map(|p| format!("{}/{} \"{}\"{}", p.kind, p.folder, p.name, if p.replaced { " replaced" } else { "" })).collect::<Vec<_>>()),
                    Err(e) => println!("  {} FAILED: {e:#}", h["title"]),
                }
            }
        }
        println!("listed: {}", list(&homes, &[]).len());
    }
}
