//! Settings › Storage: the game versions Vesper downloaded (shared\versions) and the Rust edition's builds, with what
//! each takes and which instances use it, so unused ones can be deleted. Libraries and assets stay: versions share them,
//! and the next Play downloads whatever a version needs again.
use crate::{error::CmdResult, instances, launch::Running, paths, rust};
use anyhow::{anyhow, bail, Context, Result};
use serde_json::{json, Value};
use std::{
    collections::{HashMap, HashSet},
    path::Path,
};
use tauri::State;

fn dir_size(p: &Path) -> u64 {
    let Ok(entries) = std::fs::read_dir(p) else { return 0 };
    let mut total = 0;
    for e in entries.flatten() {
        let Ok(kind) = e.file_type() else { continue };
        if kind.is_dir() {
            total += dir_size(&e.path());
        } else if kind.is_file() {
            total += e.metadata().map(|m| m.len()).unwrap_or(0);
        }
    }
    total
}

/// The versions a version builds on: a loader's profile names vanilla in inheritsFrom, and may take another's jar.
fn parents(id: &str) -> Vec<String> {
    let Some(v) = std::fs::read(paths::version_json(id)).ok().and_then(|b| serde_json::from_slice::<Value>(&b).ok()) else {
        return Vec::new();
    };
    ["inheritsFrom", "jar"].iter().filter_map(|k| v[*k].as_str()).filter(|p| *p != id).map(String::from).collect()
}

/// Each version an instance needs, with the names of the instances that need it.
fn users() -> HashMap<String, Vec<String>> {
    let mut out: HashMap<String, Vec<String>> = HashMap::new();
    for inst in instances::list().unwrap_or_default() {
        let mut seen = HashSet::new();
        let mut next: Vec<String> = [&inst.version_id, &inst.mc_version].into_iter().filter(|s| !s.is_empty()).cloned().collect();
        while let Some(id) = next.pop() {
            if !seen.insert(id.clone()) {
                continue;
            }
            next.extend(parents(&id));
            out.entry(id).or_default().push(inst.name.clone());
        }
    }
    out
}

fn folders(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(dir)
        .map(|r| r.flatten().filter(|e| e.file_type().map(|t| t.is_dir()).unwrap_or(false)).filter_map(|e| e.file_name().into_string().ok()).collect())
        .unwrap_or_default();
    names.sort_by(|a, b| b.cmp(a));
    names
}

fn list() -> Value {
    let used = users();
    let versions: Vec<Value> = folders(&paths::versions())
        .into_iter()
        .map(|id| {
            let size = dir_size(&paths::versions().join(&id));
            json!({ "id": id, "size": size, "used_by": used.get(&id).cloned().unwrap_or_default() })
        })
        .collect();
    let current = rust::current_build();
    let builds: Vec<Value> = folders(&paths::rust().join("builds"))
        .into_iter()
        .map(|id| {
            let size = dir_size(&paths::rust().join("builds").join(&id)) + dir_size(&paths::rust().join("prepared").join(&id));
            json!({ "id": id, "size": size, "current": id == current })
        })
        .collect();
    json!({ "versions": versions, "rust_builds": builds })
}

#[tauri::command]
pub async fn storage_list() -> CmdResult<Value> {
    Ok(tokio::task::spawn_blocking(list).await.map_err(|e| anyhow!("{e}"))?)
}

fn delete_version_inner(id: &str) -> Result<()> {
    paths::safe_file_name(id)?;
    if let Some(names) = users().get(id) {
        bail!("{} uses this version. Delete the instance first, or change its version.", names.join(", "));
    }
    let dir = paths::versions().join(id);
    if !dir.is_dir() {
        bail!("That version isn't downloaded");
    }
    std::fs::remove_dir_all(&dir).context("Could not delete the version's folder")
}

#[tauri::command]
pub fn delete_version(id: String, running: State<'_, Running>) -> CmdResult<()> {
    if !running.0.lock().unwrap().is_empty() {
        return Err(anyhow!("Close the game before deleting versions").into());
    }
    Ok(delete_version_inner(&id)?)
}

#[tauri::command]
pub fn delete_rust_build(id: String, running: State<'_, Running>) -> CmdResult<()> {
    paths::safe_file_name(&id)?;
    if !running.0.lock().unwrap().is_empty() {
        return Err(anyhow!("Close the game before deleting builds").into());
    }
    if id == rust::current_build() {
        return Err(anyhow!("Play uses this build").into());
    }
    let builds = paths::rust().join("builds").join(&id);
    if !builds.is_dir() {
        return Err(anyhow!("That build isn't here").into());
    }
    std::fs::remove_dir_all(&builds).context("Could not delete the build")?;
    let _ = std::fs::remove_dir_all(paths::rust().join("prepared").join(&id));
    Ok(())
}
