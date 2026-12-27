//! Builds the Java command line from Mojang's version JSON and runs the game,
//! streaming stdout/stderr to the UI console.
use crate::{auth, error::CmdResult, hud, instances, loaders, mojang, paths, perf, rust};
use anyhow::{anyhow, Context, Result};
use serde_json::{json, Value};
use std::{collections::HashMap, io::Read, path::Path, process::Stdio, sync::Mutex};
use tauri::{AppHandle, Emitter, Manager, State};
use tokio::{
    io::{AsyncBufReadExt, AsyncRead, BufReader},
    process::{Child, Command},
    sync::oneshot,
};

#[derive(Default)]
pub struct Running(pub Mutex<HashMap<String, oneshot::Sender<()>>>);

const SEP: &str = if cfg!(windows) { ";" } else { ":" };

fn stage(app: &AppHandle, id: &str, s: &str) {
    let _ = app.emit("launch-stage", json!({"id": id, "stage": s}));
}

fn sub(s: &str, vars: &HashMap<&str, String>) -> String {
    let mut r = s.to_string();
    for (k, v) in vars {
        r = r.replace(&format!("${{{k}}}"), v);
    }
    r
}

fn expand(list: &Value, vars: &HashMap<&str, String>) -> Vec<String> {
    let mut out = vec![];
    for a in list.as_array().into_iter().flatten() {
        match a {
            Value::String(s) => out.push(sub(s, vars)),
            Value::Object(_) if mojang::rules_ok(a.get("rules")) => match &a["value"] {
                Value::String(s) => out.push(sub(s, vars)),
                Value::Array(vs) => out.extend(vs.iter().filter_map(|x| x.as_str()).map(|s| sub(s, vars))),
                _ => {}
            },
            _ => {}
        }
    }
    out
}

/// The version's own part of the command line: its JVM arguments (or, for old versions, the library path and
/// classpath), the main class and its game arguments, for this OS.
pub(crate) fn version_args(v: &Value, vars: &HashMap<&str, String>, natives_dir: &Path, cp: &[String]) -> Result<Vec<String>> {
    let mut args = vec![];
    if v["arguments"]["jvm"].is_array() {
        args.extend(expand(&v["arguments"]["jvm"], vars));
    } else {
        // Old versions list no JVM arguments, so none of the macOS one either: GLFW/LWJGL must run on the
        // first thread there.
        if cfg!(target_os = "macos") {
            args.push("-XstartOnFirstThread".into());
        }
        args.push(format!("-Djava.library.path={}", natives_dir.display()));
        args.push("-cp".into());
        args.push(cp.join(SEP));
    }
    args.push(v["mainClass"].as_str().ok_or_else(|| anyhow!("Version has no mainClass"))?.to_string());
    if v["arguments"]["game"].is_array() {
        args.extend(expand(&v["arguments"]["game"], vars));
    } else if let Some(legacy) = v["minecraftArguments"].as_str() {
        args.extend(legacy.split_whitespace().map(|s| sub(s, vars)));
    }
    Ok(args)
}

pub(crate) fn extract_natives(jars: &[std::path::PathBuf], dir: &Path) -> Result<()> {
    let _ = std::fs::remove_dir_all(dir);
    std::fs::create_dir_all(dir)?;
    for j in jars {
        let mut z = zip::ZipArchive::new(std::fs::File::open(j)?)?;
        for i in 0..z.len() {
            let mut e = z.by_index(i)?;
            let Some(rel) = e.enclosed_name() else { continue };
            if e.is_dir() || rel.starts_with("META-INF") {
                continue;
            }
            let out = dir.join(rel.file_name().unwrap_or_default());
            let mut buf = vec![];
            e.read_to_end(&mut buf)?;
            std::fs::write(out, buf)?;
        }
    }
    Ok(())
}

/// One line of text for the instance's console.
pub fn log(app: &AppHandle, id: &str, line: &str, stream: &str) {
    let _ = app.emit("game-log", json!({"id": id, "line": line, "stream": stream}));
}

/// Take over a running game: stream its output to the console, allow Stop, report its exit.
pub fn supervise(app: &AppHandle, running: &Running, id: String, mut child: Child) {
    if let Some(o) = child.stdout.take() { pipe(app.clone(), id.clone(), o, "out"); }
    if let Some(e) = child.stderr.take() { pipe(app.clone(), id.clone(), e, "err"); }
    let (tx, rx) = oneshot::channel::<()>();
    running.0.lock().unwrap().insert(id.clone(), tx);
    if let Ok(inst) = crate::instances::load(&id) {
        let game_owns = inst.loader == "rust" && crate::rust::game_shows_presence();
        crate::presence::playing(&inst.name, &crate::presence::detail(&inst.mc_version, &inst.loader), game_owns);
    }
    let app2 = app.clone();
    tokio::spawn(async move {
        let code = tokio::select! {
            s = child.wait() => s.ok().and_then(|s| s.code()),
            _ = rx => { let _ = child.kill().await; None }
        };
        app2.state::<Running>().0.lock().unwrap().remove(&id);
        crate::presence::stopped();
        let _ = app2.emit("game-exit", json!({"id": id, "code": code}));
    });
}

fn pipe<R: AsyncRead + Unpin + Send + 'static>(app: AppHandle, id: String, r: R, stream: &'static str) {
    tokio::spawn(async move {
        let mut rd = BufReader::new(r);
        let mut buf = Vec::new();
        loop {
            buf.clear();
            match rd.read_until(b'\n', &mut buf).await {
                Ok(0) | Err(_) => break,
                Ok(_) => {
                    let line = String::from_utf8_lossy(&buf).trim_end().to_string();
                    let _ = app.emit("game-log", json!({"id": id, "line": line, "stream": stream}));
                }
            }
        }
    });
}

#[tauri::command]
pub async fn play(app: AppHandle, state: State<'_, Running>, id: String) -> CmdResult<()> {
    if state.0.lock().unwrap().contains_key(&id) {
        return Err(anyhow!("This instance is already running").into());
    }
    let mut inst = instances::load(&id)?;

    // Bedrock starts by itself, with the account signed in inside the game; there is no process to watch.
    if inst.loader == "bedrock" {
        crate::bedrock::start(&app)?;
        inst.last_played = instances::now();
        instances::save(&inst)?;
        return Ok(());
    }

    stage(&app, &id, "Checking your account");
    let sess = auth::session().await?;

    // Rust instances run Horizon instead of Java.
    if inst.loader == "rust" {
        rust::play(app.clone(), state.inner(), inst, sess).await?;
        return Ok(());
    }

    stage(&app, &id, "Preparing version");
    if inst.version_id.is_empty() || !paths::version_json(&inst.version_id).exists() {
        loaders::install(&app, &mut inst).await?;
        instances::save(&inst)?;
    }
    let v = mojang::resolve(&inst.version_id).await?;
    let game_dir = paths::game_dir(&id);
    tokio::fs::create_dir_all(&game_dir).await?;

    stage(&app, &id, "Downloading game files");
    let libs = mojang::ensure_game(&app, &v).await?;
    stage(&app, &id, "Downloading assets");
    let assets = mojang::ensure_assets(&app, &v, &game_dir).await?;
    stage(&app, &id, "Preparing Java");
    let java = mojang::ensure_java(&app, &v).await?;

    // Natives: old versions need extraction; newer ones load them from the classpath jars.
    let natives_dir = paths::instance_dir(&id).join("natives");
    tokio::fs::create_dir_all(&natives_dir).await?;
    if !libs.natives.is_empty() {
        let (n, d) = (libs.natives.clone(), natives_dir.clone());
        tokio::task::spawn_blocking(move || extract_natives(&n, &d)).await??;
    }

    // Classpath. Forge/NeoForge expect `versions/<id>/<id>.jar` (ignored via -DignoreList).
    let mut cp: Vec<String> = libs.classpath.iter().map(|p| p.to_string_lossy().to_string()).collect();
    let jar = if inst.loader == "forge" || inst.loader == "neoforge" { paths::version_jar(&inst.version_id) } else { paths::version_jar(&mojang::jar_id(&v)) };
    cp.push(jar.to_string_lossy().to_string());

    let mut vars: HashMap<&str, String> = HashMap::new();
    vars.insert("auth_player_name", sess.name);
    vars.insert("auth_uuid", sess.uuid);
    vars.insert("auth_access_token", sess.token);
    vars.insert("auth_xuid", String::new());
    vars.insert("clientid", String::new());
    vars.insert("user_type", "msa".into());
    vars.insert("user_properties", "{}".into());
    vars.insert("version_name", v["id"].as_str().unwrap_or(&inst.version_id).to_string());
    vars.insert("version_type", v["type"].as_str().unwrap_or("release").to_string());
    vars.insert("game_directory", game_dir.to_string_lossy().to_string());
    vars.insert("assets_root", paths::assets().to_string_lossy().to_string());
    vars.insert("assets_index_name", assets.index_id.clone());
    vars.insert("game_assets", assets.game_assets.to_string_lossy().to_string());
    vars.insert("natives_directory", natives_dir.to_string_lossy().to_string());
    vars.insert("library_directory", paths::libraries().to_string_lossy().to_string());
    vars.insert("classpath_separator", SEP.into());
    vars.insert("classpath", cp.join(SEP));
    vars.insert("launcher_name", "Vesper".into());
    vars.insert("launcher_version", env!("CARGO_PKG_VERSION").into());

    // Memory, garbage collector and priority are tuned for the profile (perf.rs). The player's own
    // arguments come last so they always win.
    let java_major = v["javaVersion"]["majorVersion"].as_u64().unwrap_or(8) as u32;
    let plan = perf::plan(&inst.perf, inst.ram_mb, java_major, perf::total_ram_mb());
    for n in &plan.notes {
        log(&app, &id, &format!("[Vesper] {n}"), "out");
    }
    if inst.hud {
        if let Err(e) = hud::sync(&id) {
            log(&app, &id, &format!("[Vesper] Could not update the HUD settings: {e:#}"), "err");
        }
    }
    let mut args: Vec<String> = vec![
        format!("-Xmx{}M", plan.xmx_mb),
        format!("-Xms{}M", plan.xms_mb),
        "-Dlog4j2.formatMsgNoLookups=true".into(), // Log4Shell mitigation for older versions
    ];
    args.extend(plan.flags.iter().cloned());
    if inst.hud {
        match hud::agent_args(&id, &inst.mc_version, &java) {
            Ok(a) => {
                log(&app, &id, &format!("[Vesper] In-game HUD agent added: {}", a[0]), "out");
                args.extend(a);
            }
            Err(e) => log(&app, &id, &format!("[Vesper] The in-game HUD was not started: {e:#}"), "err"),
        }
    }
    args.extend(inst.jvm_args.split_whitespace().map(String::from));
    args.extend(version_args(&v, &vars, &natives_dir, &cp)?);

    stage(&app, &id, "Launching");
    let mut cmd = Command::new(&java);
    cmd.args(&args).current_dir(&game_dir).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
    #[cfg(windows)]
    cmd.creation_flags(0x0800_0000 | if plan.high_priority { 0x0000_8000 } else { 0 }); // CREATE_NO_WINDOW (no stray console) | ABOVE_NORMAL_PRIORITY_CLASS
    let child = cmd.spawn().with_context(|| format!("Could not start Java at {}", java.display()))?;

    inst.last_played = instances::now();
    let _ = instances::save(&inst);
    supervise(&app, state.inner(), id.clone(), child);
    stage(&app, &id, "Running");
    Ok(())
}

#[tauri::command]
pub fn kill_game(state: State<'_, Running>, id: String) {
    if let Some(tx) = state.0.lock().unwrap().remove(&id) {
        let _ = tx.send(());
    }
}

#[tauri::command]
pub fn running_instances(state: State<'_, Running>) -> Vec<String> {
    state.0.lock().unwrap().keys().cloned().collect()
}

/// Starts real Minecraft on this computer with the same pieces Play uses (rules, natives, Mojang's Java for this
/// OS, the version's arguments) and checks it gets as far as drawing. It downloads the game, so it is ignored by
/// default: CI runs it on Windows, Linux (under Xvfb) and macOS with `cargo test -- --ignored smoke`.
/// `SMOKE_MC` picks the version (default: the newest release); `SMOKE_SECS` how long to wait (default 240).
#[cfg(test)]
mod smoke {
    use super::*;
    use crate::download::{download_one, get_json, unique, Job};
    use futures_util::StreamExt;
    use tokio::io::AsyncBufReadExt;

    async fn fetch(jobs: Vec<Job>) {
        let results: Vec<_> = futures_util::stream::iter(unique(jobs)).map(|j| async move { (download_one(&j).await, j.url) }).buffer_unordered(16).collect().await;
        for (r, url) in results {
            r.unwrap_or_else(|e| panic!("{url}: {e:#}"));
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "downloads Minecraft and starts it"]
    async fn smoke_start_minecraft() {
        let id = match std::env::var("SMOKE_MC") {
            Ok(v) if !v.is_empty() => v,
            _ => get_json::<Value>("https://piston-meta.mojang.com/mc/game/version_manifest_v2.json").await.unwrap()["latest"]["release"].as_str().unwrap().to_string(),
        };
        let wait = std::env::var("SMOKE_SECS").ok().and_then(|s| s.parse().ok()).unwrap_or(240u64);
        println!("smoke: Minecraft {id} on {} ({})", mojang::OS_NAME, std::env::consts::ARCH);

        let v = mojang::resolve(&id).await.unwrap();
        let libs = mojang::collect_libs(&v);
        let mut jobs = libs.jobs.clone();
        let c = &v["downloads"]["client"];
        jobs.push(Job { url: c["url"].as_str().unwrap().into(), path: paths::version_jar(&mojang::jar_id(&v)), sha1: c["sha1"].as_str().map(String::from), size: c["size"].as_u64() });
        let ai = &v["assetIndex"];
        let index_id = ai["id"].as_str().unwrap().to_string();
        jobs.push(Job { url: ai["url"].as_str().unwrap().into(), path: paths::assets().join("indexes").join(format!("{index_id}.json")), sha1: ai["sha1"].as_str().map(String::from), size: None });
        fetch(jobs).await;
        // The assets the game cannot start without (textures, the fonts, the vanilla packs); sounds are skipped
        // to keep the download small, which the game only warns about.
        let index: Value = serde_json::from_slice(&std::fs::read(paths::assets().join("indexes").join(format!("{index_id}.json"))).unwrap()).unwrap();
        let objects: Vec<Job> = index["objects"]
            .as_object()
            .unwrap()
            .iter()
            .filter(|(name, _)| !name.ends_with(".ogg"))
            .filter_map(|(_, o)| {
                let h = o["hash"].as_str()?;
                Some(Job { url: format!("https://resources.download.minecraft.net/{}/{h}", &h[..2]), path: paths::assets().join("objects").join(&h[..2]).join(h), sha1: Some(h.into()), size: o["size"].as_u64() })
            })
            .collect();
        fetch(objects).await;

        let comp =v["javaVersion"]["component"].as_str().unwrap_or("jre-legacy").to_string();
        let rt = mojang::runtime_plan(&comp).await.unwrap();
        fetch(rt.jobs.clone()).await;
        mojang::finish_runtime(&rt).unwrap();
        println!("smoke: Java {comp} at {}", rt.java.display());

        let dir = std::env::temp_dir().join(format!("vesper-smoke-{id}"));
        let (game_dir, natives_dir) = (dir.join("game"), dir.join("natives"));
        std::fs::create_dir_all(&game_dir).unwrap();
        std::fs::create_dir_all(&natives_dir).unwrap();
        if !libs.natives.is_empty() {
            extract_natives(&libs.natives, &natives_dir).unwrap();
        }
        let mut cp: Vec<String> = libs.classpath.iter().map(|p| p.to_string_lossy().to_string()).collect();
        cp.push(paths::version_jar(&mojang::jar_id(&v)).to_string_lossy().to_string());

        let mut vars: HashMap<&str, String> = HashMap::new();
        for (k, val) in [
            ("auth_player_name", "VesperSmoke".to_string()),
            ("auth_uuid", "00000000000000000000000000000000".into()),
            ("auth_access_token", "0".into()),
            ("auth_xuid", String::new()),
            ("clientid", String::new()),
            ("user_type", "msa".into()),
            ("user_properties", "{}".into()),
            ("version_name", id.clone()),
            ("version_type", "release".into()),
            ("game_directory", game_dir.to_string_lossy().to_string()),
            ("assets_root", paths::assets().to_string_lossy().to_string()),
            ("assets_index_name", index_id.clone()),
            ("game_assets", paths::assets().to_string_lossy().to_string()),
            ("natives_directory", natives_dir.to_string_lossy().to_string()),
            ("library_directory", paths::libraries().to_string_lossy().to_string()),
            ("classpath_separator", SEP.into()),
            ("classpath", cp.join(SEP)),
            ("launcher_name", "Vesper".into()),
            ("launcher_version", env!("CARGO_PKG_VERSION").into()),
        ] {
            vars.insert(k, val);
        }
        let mut args = vec!["-Xmx2G".to_string(), "-Dlog4j2.formatMsgNoLookups=true".into()];
        args.extend(version_args(&v, &vars, &natives_dir, &cp).unwrap());

        let mut child = Command::new(&rt.java).args(&args).current_dir(&game_dir).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true).spawn().unwrap();
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<String>();
        for r in [Box::new(child.stdout.take().unwrap()) as Box<dyn AsyncRead + Unpin + Send>, Box::new(child.stderr.take().unwrap())] {
            let tx = tx.clone();
            tokio::spawn(async move {
                let mut lines = BufReader::new(r).lines();
                while let Ok(Some(l)) = lines.next_line().await {
                    let _ = tx.send(l);
                }
            });
        }
        drop(tx);

        let deadline = tokio::time::Instant::now() + std::time::Duration::from_secs(wait);
        let mut drew = false;
        let mut crash = None;
        loop {
            match tokio::time::timeout_at(deadline, rx.recv()).await {
                Ok(Some(l)) => {
                    println!("game| {l}");
                    if l.contains("Created:") && l.contains("atlas") {
                        drew = true;
                        break;
                    }
                    if l.contains("Game crashed") || l.contains("Minecraft Crash Report") || l.contains("Exception in thread \"main\"") || l.contains("Could not find or load main class") {
                        crash = Some(l);
                    }
                }
                Ok(None) => break, // the game exited
                Err(_) => break,   // timed out
            }
        }
        if !drew {
            // Say how it ended: the exit status, and the JVM's own report if it died in native code.
            if let Ok(Some(status)) = child.try_wait() {
                println!("smoke: the game exited by itself: {status}");
            }
            for e in std::fs::read_dir(&game_dir).into_iter().flatten().flatten() {
                if e.file_name().to_string_lossy().starts_with("hs_err_pid") {
                    let text = std::fs::read_to_string(e.path()).unwrap_or_default();
                    println!("smoke: native crash report {}:\n{}", e.path().display(), text.lines().take(40).collect::<Vec<_>>().join("\n"));
                }
            }
        }
        let _ = child.kill().await;
        assert!(crash.is_none() || drew, "Minecraft {id} crashed: {}", crash.unwrap_or_default());
        assert!(drew, "Minecraft {id} did not get as far as building its texture atlas within {wait}s");
        println!("smoke: Minecraft {id} started and drew on {}", mojang::OS_NAME);
    }
}
