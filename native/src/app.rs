//! Everything the pages do, wired to the launcher's own backend (the `src-tauri/src` modules built into this app),
//! so Play, installs, sign-in and saving behave exactly like the current launcher. Slow work runs on a Tokio runtime
//! and comes back to the window's thread with `upgrade_in_event_loop`; the window's state lives in `St`.

use crate::*;
use serde_json::{json, Value};
use slint::{Color, ComponentHandle, Image, Model, ModelRc, SharedString, Timer, TimerMode, VecModel};
use std::cell::RefCell;
use std::collections::{HashMap, HashSet};
use std::future::Future;
use std::sync::OnceLock;
use std::time::Duration;
use tauri::{AppHandle, Manager};

static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
static APP: OnceLock<AppHandle> = OnceLock::new();

fn rt() -> &'static tokio::runtime::Runtime { RT.get_or_init(|| tokio::runtime::Runtime::new().expect("tokio")) }
fn app() -> &'static AppHandle { APP.get().expect("app") }
fn games() -> tauri::State<'static, launch::Running> { app().state_static::<launch::Running>() }

/// Run `fut` in the background, then `done` on the window's thread with its result.
fn spawn<T: Send + 'static>(u: &AppWindow, fut: impl Future<Output = T> + Send + 'static, done: impl FnOnce(&AppWindow, T) + Send + 'static) {
    let weak = u.as_weak();
    rt().spawn(async move {
        let r = fut.await;
        let _ = weak.upgrade_in_event_loop(move |u| done(&u, r));
    });
}

/// Same, for blocking work (downloads with ureq, decoding pictures).
fn thread<T: Send + 'static>(u: &AppWindow, work: impl FnOnce() -> T + Send + 'static, done: impl FnOnce(&AppWindow, T) + Send + 'static) {
    let weak = u.as_weak();
    std::thread::spawn(move || {
        let r = work();
        let _ = weak.upgrade_in_event_loop(move |u| done(&u, r));
    });
}

fn m<T: Clone + 'static>(v: Vec<T>) -> ModelRc<T> { ModelRc::new(VecModel::from(v)) }
fn js<T: serde::Serialize>(v: T) -> Value { serde_json::to_value(v).unwrap_or_default() }
fn s(v: &Value) -> String { v.as_str().unwrap_or_default().to_string() }
fn open(target: &str) { use tauri_plugin_opener::OpenerExt; let _ = app().opener().open_url(target, None::<&str>); }

#[derive(Default)]
struct St {
    insts: Vec<instances::Instance>,
    running: HashMap<String, String>,
    favs: HashSet<String>,
    accounts: Vec<Value>,
    heads: HashMap<String, (Image, Image)>,
    ask: Option<Box<dyn FnOnce(&AppWindow)>>,
    toast_timer: Timer,
    progress_timer: Timer,
    search_timer: Timer,
    hud_timer: Timer,
    copied_timer: Timer,
    // Mod Library
    hits: Vec<Value>,
    total: usize,
    horizon: bool,
    request: u64,
    kind: (i32, i32, i32), // tab, source (0 Modrinth, 1 CurseForge, 2 Horizon), Horizon type
    cat_names: Vec<String>,
    cf_cats: HashMap<String, Vec<(String, String)>>,
    modrinth_cats: Option<Value>,
    installed: Vec<Value>,
    // a project's details window: (instance, horizon, curseforge, modpack, project id, list row), its version ids
    proj: Option<(instances::Instance, bool, bool, bool, String, usize)>,
    proj_versions: Vec<String>,
    proj_token: u64,
    proj_page: String,
    // Bedrock: the list, its search, and the project whose window is open (id and list row; None: a Mod Library one)
    bed_hits: Vec<Value>,
    bed_total: usize,
    bed_request: u64,
    bed_kind: Option<usize>,
    bed_cats: HashMap<usize, Vec<(String, String)>>,
    bed_items: Vec<Value>,
    bed_timer: Timer,
    bed_proj: Option<(String, usize)>,
    // the New / Edit window
    form_inst: Option<instances::Instance>,
    versions: Vec<(String, String)>,
    shown_versions: Vec<String>,
    loader_versions: Vec<String>,
    form_token: u64,
    // the game log: lines per instance, and the one shown
    logs: HashMap<String, Vec<LogLine>>,
    console_id: Option<String>,
    console_model: Option<std::rc::Rc<VecModel<LogLine>>>,
    // the rest
    login_url: String,
    hud: Value,
    storage: Vec<(bool, String)>,
}

thread_local! { static ST: RefCell<St> = RefCell::new(St::default()); }
fn st<R>(f: impl FnOnce(&mut St) -> R) -> R { ST.with(|s| f(&mut s.borrow_mut())) }

// ---------- toasts, questions, progress ----------

fn toast(u: &AppWindow, text: &str, kind: i32) {
    u.set_toast_text(text.into());
    u.set_toast_kind(kind);
    u.set_toast_shown(true);
    let w = u.as_weak();
    let secs = if kind == 2 { 6 } else { 4 };
    st(|s| s.toast_timer.start(TimerMode::SingleShot, Duration::from_secs(secs), move || { if let Some(u) = w.upgrade() { u.set_toast_shown(false); } }));
}

/// A question with Cancel and `ok`; `then` runs only on `ok`.
fn ask(u: &AppWindow, text: &str, ok: &str, then: impl FnOnce(&AppWindow) + 'static) {
    st(|s| s.ask = Some(Box::new(then)));
    u.set_ask_text(text.into());
    u.set_ask_ok(ok.into());
    u.set_ask_open(true);
}

fn on_event(u: &AppWindow, ev: &str, v: Value) {
    match ev {
        "progress" => {
            let (done, total) = (v["done"].as_f64().unwrap_or(0.0), v["total"].as_f64().unwrap_or(0.0));
            u.set_progress_label(s(&v["label"]).into());
            u.set_progress_done(done as f32);
            u.set_progress_total(total.max(1.0) as f32);
            let w = u.as_weak();
            st(|s| {
                if done >= total {
                    s.progress_timer.start(TimerMode::SingleShot, Duration::from_millis(1400), move || { if let Some(u) = w.upgrade() { u.set_progress_total(0.0); } });
                } else {
                    s.progress_timer.stop();
                }
            });
        }
        "launch-stage" => set_stage(u, &s(&v["id"]), Some(&s(&v["stage"]))),
        "game-log" => append_log(u, &s(&v["id"]), &s(&v["line"]), v["stream"] == "err"),
        "game-exit" => {
            let code = v["code"].as_i64();
            append_log(u, &s(&v["id"]), &format!("Game closed (exit code {})", code.map(|c| c.to_string()).unwrap_or_else(|| "killed".into())), code.unwrap_or(0) != 0);
            set_stage(u, &s(&v["id"]), None);
            if let Some(code) = v["code"].as_i64().filter(|c| *c != 0) {
                toast(u, &format!("Minecraft closed with an error (exit code {code})."), 2);
            }
        }
        "phone-share" => phone_event(u, &v),
        _ => {}
    }
}

// ---------- instances and Play ----------

fn favs_file() -> std::path::PathBuf { paths::root().join("native-favourites.json") }

fn reload_instances(u: &AppWindow) {
    let mut list = instances::list().unwrap_or_default();
    let favs = st(|s| s.favs.clone());
    list.sort_by(|a, b| b.last_played.cmp(&a.last_played));
    list.sort_by_key(|i| !favs.contains(&i.id)); // favourites first (byFav in state.js)
    // the Mod Library keeps its instance when the order changes; when that one is gone it goes to the first
    let was = mod_inst(u).map(|i| i.id);
    let now = was.as_ref().and_then(|id| list.iter().position(|i| i.id == *id));
    st(|s| s.insts = list);
    show_instances(u);
    u.set_mod_target(now.unwrap_or(0) as i32);
    if now.is_none() && (was.is_some() || !u.get_mod_empty().is_empty()) { search_soon(u); }
}

/// Update the instance rows in place when the list keeps its length, so cards don't replay their entrance.
fn show_instances(u: &AppWindow) {
    let (insts, running, favs) = st(|s| (s.insts.clone(), s.running.clone(), s.favs.clone()));
    let rows: Vec<InstanceData> = insts.iter().map(|i| InstanceData {
        id: i.id.as_str().into(),
        name: i.name.as_str().into(),
        loader: i.loader.as_str().into(),
        loader_name: data::loader_name(&i.loader).into(),
        mc: i.mc_version.as_str().into(),
        extra: if i.loader == "bedrock" { "".into() } else if i.loader == "rust" { "No Java".into() } else { data::ram_label(i.ram_mb as u64).into() },
        played: data::ago(i.last_played).into(),
        fav: favs.contains(&i.id),
        hud: i.hud,
        rust: i.loader == "rust",
        stage: running.get(&i.id).cloned().unwrap_or_default().into(),
    }).collect();
    let cur = u.get_instances();
    if cur.row_count() == rows.len() && rows.iter().enumerate().all(|(n, r)| cur.row_data(n).map(|c| c.id == r.id).unwrap_or(false)) {
        for (n, r) in rows.into_iter().enumerate() {
            if cur.row_data(n).as_ref() != Some(&r) { cur.set_row_data(n, r); }
        }
    } else {
        u.set_instances(m(rows));
    }
    u.set_mod_targets(m(insts.iter().map(|i| SharedString::from(format!("{} ({} {})", i.name, data::loader_name(&i.loader), i.mc_version))).collect()));
}

fn set_stage(u: &AppWindow, id: &str, stage: Option<&str>) {
    st(|s| match stage {
        Some(t) => { s.running.insert(id.to_string(), t.to_string()); }
        None => { s.running.remove(id); }
    });
    show_instances(u);
}

/// Play (play() in shell.js): a running game opens its log instead.
fn play(u: &AppWindow, n: usize) {
    let Some(inst) = st(|s| s.insts.get(n).cloned()) else { return };
    if inst.loader == "bedrock" { return play_bedrock(u, inst.id); }
    if st(|s| s.accounts.is_empty()) {
        toast(u, "Sign in with a Microsoft account first.", 2);
        let w = u.as_weak();
        Timer::single_shot(Duration::from_millis(520), move || { if let Some(u) = w.upgrade() { u.set_page(4); } });
        return;
    }
    if st(|s| s.running.contains_key(&inst.id)) { return open_console(u, &inst.id); }
    st(|s| s.logs.insert(inst.id.clone(), vec![]));
    set_stage(u, &inst.id, Some("Starting"));
    open_console(u, &inst.id);
    let id = inst.id.clone();
    spawn(u, launch::play(app().clone(), games(), id.clone()), move |u, r| match r {
        Ok(()) => { if st(|s| s.running.contains_key(&id)) { set_stage(u, &id, Some("Running")); } reload_instances(u); } // "Played", and the version of an updated Rust game
        Err(e) => { set_stage(u, &id, None); append_log(u, &id, &format!("Launch failed: {}", e.0), true); toast(u, &e.0, 2); }
    });
}

/// Bedrock opens on its own, with the account signed in inside the game: no log to show, and nothing to wait for.
fn play_bedrock(u: &AppWindow, id: String) {
    if st(|s| s.running.contains_key(&id)) { return; }
    set_stage(u, &id, Some("Starting"));
    spawn(u, launch::play(app().clone(), games(), id.clone()), move |u, r| {
        if let Err(e) = r { set_stage(u, &id, None); return toast(u, &e.0, 2); }
        let w = u.as_weak();
        Timer::single_shot(Duration::from_secs(5), move || { if let Some(u) = w.upgrade() { set_stage(&u, &id, None); reload_instances(&u); } });
    });
}

fn open_data_folder() { use tauri_plugin_opener::OpenerExt; let _ = app().opener().open_path(paths::root().to_string_lossy(), None::<&str>); }

/// Import .mrpack: pick a Modrinth modpack file and make an instance from it.
fn import_mrpack(u: &AppWindow) {
    let Some(path) = rfd::FileDialog::new().add_filter("Modrinth modpack", &["mrpack"]).pick_file() else { return };
    toast(u, "Importing modpack...", 0);
    spawn(u, modrinth::import_mrpack(app().clone(), path.to_string_lossy().into_owned()), |u, r| match r {
        Ok(i) => { toast(u, &format!("Imported {}", i.name), 1); reload_instances(u); }
        Err(e) => toast(u, &e.0, 2),
    });
}

fn log_line(line: &str, err: bool) -> LogLine {
    let lvl = ["/ERROR]", "/FATAL]"].iter().any(|l| line.contains(l));
    LogLine { text: line.into(), kind: if err || lvl { 1 } else if line.contains("/WARN]") { 2 } else { 0 } }
}

fn open_console(u: &AppWindow, id: &str) {
    let name = st(|s| s.insts.iter().find(|i| i.id == id).map(|i| i.name.clone())).unwrap_or_else(|| "Game log".into());
    let model = std::rc::Rc::new(VecModel::from(st(|s| s.logs.get(id).cloned().unwrap_or_default())));
    st(|s| { s.console_id = Some(id.to_string()); s.console_model = Some(model.clone()); });
    u.set_console_title(name.into());
    u.set_console_lines(ModelRc::from(model));
    u.set_console_open(true);
    let w = u.as_weak();
    Timer::single_shot(Duration::from_millis(30), move || { if let Some(u) = w.upgrade() { u.invoke_console_follow(true); } });
}

fn append_log(u: &AppWindow, id: &str, line: &str, err: bool) {
    let l = log_line(line, err);
    let shown = st(|s| {
        let list = s.logs.entry(id.to_string()).or_default();
        list.push(l.clone());
        let trimmed = list.len() > 5000;
        if trimmed { list.drain(..1000); }
        (s.console_id.as_deref() == Some(id)).then(|| (s.console_model.clone(), trimmed, list.clone()))
    });
    let Some((Some(model), trimmed, all)) = shown else { return };
    let stick = u.invoke_console_at_bottom();
    if trimmed { model.set_vec(all); } else { model.push(l); }
    if stick && u.get_console_open() {
        let w = u.as_weak();
        Timer::single_shot(Duration::from_millis(16), move || { if let Some(u) = w.upgrade() { u.invoke_console_follow(true); } });
    }
}

fn instance_act(u: &AppWindow, n: usize, act: &str) {
    let Some(inst) = st(|s| s.insts.get(n).cloned()) else { return };
    let id = inst.id.clone();
    match act {
        "fav" => {
            let list = st(|s| {
                if !s.favs.remove(&id) { s.favs.insert(id.clone()); }
                s.favs.iter().cloned().collect::<Vec<_>>()
            });
            let _ = std::fs::write(favs_file(), serde_json::to_vec(&list).unwrap_or_default());
            show_instances(u); // keeps the order until the next visit, like the web version
        }
        "folder" if inst.loader == "bedrock" => bed_folder(u, ""),
        "folder" => { if let Err(e) = instances::open_instance_folder(app().clone(), id) { toast(u, &e.0, 2); } }
        "edit" => open_form(u, Some(inst)),
        "content" => {
            u.set_mod_target(n as i32);
            u.set_mod_tab(0);
            u.set_page(2);
            mod_search(u, true);
        }
        "boost" => ask(u, &format!("Install performance mods (such as Sodium and Lithium) into \"{}\"? They are free, from Modrinth, and can be removed in Mods and packs.", inst.name), "Install", move |u| {
            toast(u, "Installing performance mods...", 0);
            let mc = inst.mc_version.clone();
            spawn(u, optimize::optimize_instance(app().clone(), id), move |u, r| match r {
                Ok(o) => {
                    let o = js(o);
                    let n = o["installed"].as_array().map(|a| a.len()).unwrap_or(0);
                    let un: Vec<String> = o["unavailable"].as_array().into_iter().flatten().map(s).collect();
                    let tail = if un.is_empty() { String::new() } else { format!(". Not available for {mc}: {}", un.join(", ")) };
                    toast(u, &format!("Installed {n} mod{}{tail}", if n == 1 { "" } else { "s" }), 1);
                }
                Err(e) => toast(u, &e.0, 2),
            });
        }),
        "hud" => {
            if inst.hud {
                match hud::hud_set(id, false) { Ok(()) => toast(u, "In-game HUD turned off for this instance", 1), Err(e) => toast(u, &e.0, 2) }
            } else {
                match hud::hud_set(id.clone(), true) {
                    Ok(()) => {
                        toast(u, if inst.loader == "rust" { "In-game HUD turned on. Press the HUD editor button in the pause menu to adjust it in game." } else { "In-game HUD turned on. Style it on the In-game HUD page, or open the pause menu in game and click the Vesper button to customise it there." }, 1);
                        if (inst.loader == "fabric" || inst.loader == "quilt") && inst.mc_version == "1.21.4" {
                            ask(u, "Also install the Fabric add-on? It adds coordinates, ping, direction, armor and potion effects.", "Install", move |u| {
                                toast(u, "Installing the add-on...", 0);
                                spawn(u, hud::hud_install(app().clone(), id), |u, r| match r { Ok(_) => toast(u, "Add-on installed", 1), Err(e) => toast(u, &e.0, 2) });
                            });
                        }
                    }
                    Err(e) => toast(u, &e.0, 2),
                }
            }
            reload_instances(u);
        }
        "delete" if inst.loader == "bedrock" => ask(u, &format!("Take \"{}\" out of Vesper? The game, your worlds and your packs stay on this PC.", inst.name), "Remove", move |u| {
            match instances::delete_instance(id, games()) { Ok(()) => toast(u, "Removed from Vesper", 1), Err(e) => toast(u, &e.0, 2) }
            reload_instances(u);
        }),
        "delete" => ask(u, &format!("Delete \"{}\" with all its worlds and mods? This cannot be undone.", inst.name), "Delete", move |u| {
            match instances::delete_instance(id, games()) { Ok(()) => toast(u, "Instance deleted", 1), Err(e) => toast(u, &e.0, 2) }
            reload_instances(u);
        }),
        _ => {}
    }
}

// ---------- the New / Edit instance window ----------

const LOADERS: [&str; 6] = ["vanilla", "fabric", "quilt", "forge", "neoforge", "rust"];
const PERFS: [&str; 4] = ["auto", "fps", "lowram", "off"];
const RUST_NOTE: &str = "Rust runs Minecraft 26.4.1 natively, rewritten in Rust with no Java, so memory and Java settings do not apply. Mods come from the Horizon library; resource packs and shaders from Modrinth. You need a graphics card with Vulkan or DirectX 12. The first launch downloads the Rust build and prepares the game from your own Minecraft account, which takes a few minutes.";

const BED_NOTE: &str = "Vesper starts the Bedrock Edition installed on this PC, and puts add-ons, texture packs, maps and skins from CurseForge into it. Sign in and pick your settings inside the game.";
const BED_MISSING: &str = "Bedrock isn't installed on this PC. Vesper starts the copy you own: install it from the Microsoft Store or the Xbox app, open it once, then come back.";
const BED_ONE: &str = "You already have a Bedrock instance. There is one Bedrock game on a PC, so one is enough.";

fn type_of(t: &str) -> i32 { match t { "release" => 0, "snapshot" => 1, _ => 2 } }

fn open_form(u: &AppWindow, inst: Option<instances::Instance>) {
    u.set_form_edit(inst.is_some());
    u.set_form_name(inst.as_ref().map(|i| i.name.clone()).unwrap_or_default().into());
    u.set_form_loader(inst.as_ref().and_then(|i| LOADERS.iter().position(|l| *l == i.loader)).unwrap_or(0) as i32);
    u.set_form_ram(inst.as_ref().map(|i| i.ram_mb).unwrap_or_else(|| settings::load().default_ram_mb) as f32);
    u.set_form_perf(inst.as_ref().and_then(|i| PERFS.iter().position(|p| *p == i.perf)).unwrap_or(0) as i32);
    u.set_form_jvm(inst.as_ref().map(|i| i.jvm_args.clone()).unwrap_or_default().into());
    u.set_form_can_bedrock(cfg!(windows));
    u.set_form_edition(inst.as_ref().is_some_and(|i| i.loader == "bedrock") as i32);
    u.set_form_note("".into());
    st(|s| s.form_inst = inst);
    u.set_form_open(true);
    if st(|s| s.versions.is_empty()) {
        u.set_form_versions(m(vec!["Loading...".into()]));
        u.set_form_ready(false);
        spawn(u, mojang::list_mc_versions(), |u, r| match r {
            Ok(list) => {
                { let v: Vec<(String, String)> = list.iter().map(|v| (s(&v["id"]), s(&v["type"]))).collect(); st(|x| x.versions = v); }
                form_type_from_instance(u);
                fill_versions(u);
                fill_loader(u);
            }
            Err(e) => if u.get_form_edition() == 0 { u.set_form_note(format!("Could not load the Minecraft versions: {}", e.0).into()); } else { fill_loader(u); }
        });
    } else {
        form_type_from_instance(u);
        fill_versions(u);
        fill_loader(u);
    }
}

fn form_type_from_instance(u: &AppWindow) {
    let t = st(|s| s.form_inst.as_ref().and_then(|i| s.versions.iter().find(|v| v.0 == i.mc_version)).map(|v| type_of(&v.1)).unwrap_or(0));
    u.set_form_type(t);
}

fn fill_versions(u: &AppWindow) {
    let t = u.get_form_type();
    let (list, want) = st(|s| {
        s.shown_versions = s.versions.iter().filter(|v| type_of(&v.1) == t).map(|v| v.0.clone()).collect();
        (s.shown_versions.clone(), s.form_inst.as_ref().map(|i| i.mc_version.clone()))
    });
    let idx = want.and_then(|w| list.iter().position(|v| *v == w)).unwrap_or(0);
    u.set_form_versions(m(list.into_iter().map(Into::into).collect()));
    u.set_form_version(idx as i32);
}

fn fill_loader(u: &AppWindow) {
    let loader = LOADERS[u.get_form_loader().clamp(0, 5) as usize];
    let mc = st(|s| s.shown_versions.get(u.get_form_version() as usize).cloned()).unwrap_or_default();
    let token = st(|s| { s.form_token += 1; s.loader_versions.clear(); s.form_token });
    u.set_form_note("".into());
    u.set_form_store(false);
    if u.get_form_edition() == 1 { // the Java / Bedrock toggle
        let edit = st(|s| s.form_inst.is_some());
        let one = !edit && st(|s| s.insts.iter().any(|i| i.loader == "bedrock"));
        let have = bedrock::version().is_some();
        u.set_form_note(if one { BED_ONE } else if have { BED_NOTE } else { BED_MISSING }.into());
        u.set_form_store(!have && !one);
        return u.set_form_ready(edit || (have && !one));
    }
    match loader {
        "rust" => { u.set_form_note(RUST_NOTE.into()); u.set_form_ready(true); }
        "vanilla" => {
            u.set_form_loader_versions(m(vec!["Not needed".into()]));
            u.set_form_loader_version(0);
            u.set_form_loader_enabled(false);
            u.set_form_ready(!mc.is_empty());
        }
        _ => {
            u.set_form_loader_versions(m(vec!["Checking...".into()]));
            u.set_form_loader_version(0);
            u.set_form_loader_enabled(true);
            u.set_form_ready(false);
            let (l, v) = (loader.to_string(), mc.clone());
            spawn(u, loaders::loader_versions(l, v), move |u, r| {
                if st(|s| s.form_token) != token { return; }
                let list = r.unwrap_or_default();
                if list.is_empty() {
                    u.set_form_loader_versions(m(vec!["None".into()]));
                    u.set_form_note(format!("{} is not available for Minecraft {mc}. Pick another version or loader.", data::loader_name(loader)).into());
                    return;
                }
                let want = st(|s| s.form_inst.as_ref().filter(|i| i.loader == loader).map(|i| i.loader_version.clone()));
                let idx = want.and_then(|w| list.iter().position(|v| *v == w)).unwrap_or(0);
                u.set_form_loader_versions(m(list.iter().enumerate().map(|(n, v)| SharedString::from(if n == 0 { format!("{v} (recommended)") } else { v.clone() })).collect()));
                u.set_form_loader_version(idx as i32);
                st(|s| s.loader_versions = list);
                u.set_form_ready(true);
            });
        }
    }
}

fn form_save(u: &AppWindow) {
    let bed = u.get_form_edition() == 1;
    let loader = if bed { "bedrock".to_string() } else { LOADERS[u.get_form_loader().clamp(0, 5) as usize].to_string() };
    let (mc, lv, old) = st(|s| (
        s.shown_versions.get(u.get_form_version() as usize).cloned().unwrap_or_default(),
        s.loader_versions.get(u.get_form_loader_version() as usize).cloned().unwrap_or_default(),
        s.form_inst.clone(),
    ));
    let mut name = u.get_form_name().trim().to_string();
    if bed && name.is_empty() && old.is_none() { name = "Bedrock".into(); }
    let ram = u.get_form_ram().round() as u32;
    let perf = PERFS[u.get_form_perf().clamp(0, 3) as usize].to_string();
    let jvm = u.get_form_jvm().to_string();
    let r = match old {
        None if bed => instances::create_instance(name, mc, loader, None, ram).map(|made| Some(made.name)),
        Some(i) => instances::update_instance(instances::Instance {
            name: if name.is_empty() { i.name.clone() } else { name },
            mc_version: mc, loader, loader_version: lv, ram_mb: ram, jvm_args: jvm, perf, ..i
        }).map(|_| None),
        None => instances::create_instance(name, mc, loader, Some(lv), ram).and_then(|made| {
            let made = if perf != "auto" || !jvm.is_empty() { instances::update_instance(instances::Instance { perf, jvm_args: jvm, ..made })? } else { made };
            Ok(Some(made.name))
        }),
    };
    match r {
        Ok(created) => {
            u.set_form_open(false);
            reload_instances(u);
            if let Some(n) = created { u.set_page(1); toast(u, &format!("Created \"{n}\""), 1); }
        }
        Err(e) => toast(u, &e.0, 2),
    }
}

// ---------- Mod Library ----------

const TYPES: [&str; 4] = ["mod", "resourcepack", "shader", "modpack"];
const RUST_TYPES: [&str; 4] = ["mod", "packs", "resourcepack", "shader"];
const SORTS: [&str; 5] = ["relevance", "downloads", "follows", "newest", "updated"];
const H_SORTS: [&str; 6] = ["relevance", "downloads", "stars", "updated", "new", "name"];

fn cap(c: &str) -> String { let mut s = c.to_string(); if let Some(f) = s.get_mut(0..1) { f.make_ascii_uppercase(); } s }

fn mod_inst(u: &AppWindow) -> Option<instances::Instance> { st(|s| s.insts.get(u.get_mod_target().max(0) as usize).cloned()) }

/// Searches wait a moment so typing doesn't send a request per key.
fn search_soon(u: &AppWindow) {
    let w = u.as_weak();
    st(|s| s.search_timer.start(TimerMode::SingleShot, Duration::from_millis(300), move || { if let Some(u) = w.upgrade() { mod_search(&u, true); } }));
}

/// The Category list: (value sent to the search, label shown).
fn set_categories(u: &AppWindow, cats: Vec<(String, String)>) {
    let mut shown: Vec<SharedString> = vec!["All categories".into()];
    shown.extend(cats.iter().map(|c| SharedString::from(c.1.as_str())));
    st(|s| s.cat_names = cats.into_iter().map(|c| c.0).collect());
    u.set_mod_categories(m(shown));
}

fn modrinth_categories(u: &AppWindow, kind: &str) {
    let filter = |all: &Value, kind: &str| -> Vec<(String, String)> {
        all.as_array().into_iter().flatten().filter(|c| c["project_type"] == kind && c["header"] == "categories").map(|c| (s(&c["name"]), cap(&s(&c["name"])))).collect()
    };
    if let Some(all) = st(|s| s.modrinth_cats.clone()) {
        set_categories(u, filter(&all, kind));
        return;
    }
    let kind = kind.to_string();
    spawn(u, modrinth::modrinth_categories(), move |u, r| {
        if let Ok(all) = r {
            st(|s| s.modrinth_cats = Some(all.clone()));
            if st(|s| s.kind.1) == 0 { set_categories(u, filter(&all, &kind)); }
        }
    });
}

fn curseforge_categories(u: &AppWindow, kind: &str) {
    if let Some(c) = st(|s| s.cf_cats.get(kind).cloned()) { return set_categories(u, c); }
    let kind = kind.to_string();
    spawn(u, curseforge::curseforge_categories(kind.clone()), move |u, r| {
        let list: Vec<(String, String)> = r.unwrap_or_default().iter().map(|c| (s(&c["id"]), s(&c["name"]))).collect();
        st(|s| s.cf_cats.insert(kind, list.clone()));
        if st(|s| s.kind.1) == 1 { set_categories(u, list); }
    });
}

/// Which list a tab shows: 0 Modrinth, 1 CurseForge, 2 the Horizon library (Rust instances' mods and packs).
fn mod_mode(u: &AppWindow, inst: &instances::Instance) -> (&'static str, i32) {
    let tab = u.get_mod_tab().clamp(0, 3) as usize;
    if inst.loader == "rust" {
        let kind = RUST_TYPES[tab];
        (kind, if tab < 2 { 2 } else { u.get_mod_source() })
    } else {
        (TYPES[tab], u.get_mod_source())
    }
}

fn mod_search(u: &AppWindow, reset: bool) {
    let Some(inst) = mod_inst(u) else {
        u.set_mod_hits(m(vec![]));
        u.set_mod_empty("Make an instance first: mods are installed into one.".into());
        return;
    };
    // Bedrock has its own content (BedrockPage)
    let bed = inst.loader == "bedrock";
    u.set_mod_bedrock(bed);
    if bed { return bed_check(u); }
    // a Rust instance has other tabs: switching between the two kinds starts on Mods
    let rust = inst.loader == "rust";
    if u.get_mod_rust() != rust { u.set_mod_rust(rust); if u.get_mod_tab() != 4 { u.set_mod_tab(0); } }
    if u.get_mod_tab() == 4 { return load_installed(u); }
    let (kind, mode) = mod_mode(u, &inst);
    let horizon = mode == 2;
    u.set_mod_horizon(horizon);
    let tab = u.get_mod_tab();
    // a different list: start from all categories
    let sub = if horizon && tab == 0 { u.get_mod_sub() } else { 0 };
    if st(|s| { let changed = s.kind != (tab, mode, sub); s.kind = (tab, mode, sub); changed }) {
        u.set_mod_category(0);
        u.set_mod_banner("".into());
        u.set_mod_native_note(false);
        match mode { 2 => set_categories(u, vec![]), 1 => curseforge_categories(u, kind), _ => modrinth_categories(u, kind) }
    }
    let (req, offset) = st(|s| {
        s.request += 1;
        if reset { s.hits.clear(); s.total = 0; }
        s.horizon = horizon;
        (s.request, s.hits.len())
    });
    if reset { u.set_mod_hits(m(vec![])); u.set_mod_count("".into()); u.set_mod_more(false); }
    u.set_mod_loading(true);
    let cat = st(|s| s.cat_names.get((u.get_mod_category() - 1).max(-1) as usize).cloned()).filter(|_| u.get_mod_category() > 0).unwrap_or_default();
    let query = u.get_mod_query().to_string();
    let sort = u.get_mod_sort().max(0) as usize;
    let hkind = if tab == 1 { "packs" } else { ["mods", "mod", "native"][sub.clamp(0, 2) as usize] };
    let done = move |u: &AppWindow, r: Result<Value, String>| {
        if st(|s| s.request) != req { return; }
        u.set_mod_loading(false);
        match r {
            Ok(v) => {
                let new: Vec<Value> = v["hits"].as_array().cloned().unwrap_or_default();
                let total = v["total_hits"].as_u64().or(v["total"].as_u64()).unwrap_or(0) as usize;
                if horizon && reset {
                    set_categories(u, v["categories"].as_array().into_iter().flatten().map(|c| (s(&c["name"]), format!("{} ({})", s(&c["name"]), c["count"].as_u64().unwrap_or(0)))).collect());
                }
                let start = st(|s| { s.hits.extend(new.iter().cloned()); s.total = total; s.hits.len() - new.len() });
                show_hits(u, start, req);
                let count = if total == 0 { String::new() } else if horizon {
                    let noun = if tab == 1 { "pack" } else { "mod" };
                    format!("{} {noun}{}", data::fmt_num(total as u64), if total == 1 { "" } else { "s" })
                } else { format!("{} results", data::fmt_num(total as u64)) };
                u.set_mod_count(count.into());
                u.set_mod_more(st(|s| s.hits.len() < total));
                if horizon {
                    let pending = v["pending"].as_u64().unwrap_or(0);
                    u.set_mod_banner(if pending == 0 { String::new() } else {
                        format!("{pending} native mod{} in Vesper's newest Rust build {} not in your game yet. Updating downloads the new build (it also happens when you press Play).", if pending > 1 { "s" } else { "" }, if pending > 1 { "are" } else { "is" })
                    }.into());
                    u.set_mod_native_note(st(|s| s.hits.iter().any(|h| matches!(h["support"].as_str(), Some("builtin" | "native" | "pending")))));
                }
                u.set_mod_empty(if horizon { "Nothing found. Try another search or category." } else { "Nothing found. Try another search, or turn off \"Only compatible\"." }.into());
            }
            Err(e) => u.set_mod_empty(match mode { 2 => format!("Could not load the Horizon library: {e}"), 1 => format!("Could not reach CurseForge: {e}"), _ => format!("Could not reach Modrinth: {e}") }.into()),
        }
    };
    if horizon {
        spawn(u, async move { horizon_mods::horizon_search(inst.id, query, hkind.into(), H_SORTS[sort.min(5)].into(), cat, offset).await.map_err(|e| e.0) }, done);
    } else {
        let compat = u.get_mod_compatible();
        let loader = if compat && kind == "mod" && inst.loader != "vanilla" { Some(inst.loader.clone()) } else { None };
        let version = if compat { Some(inst.mc_version.clone()) } else { None };
        let sort = SORTS[sort.min(4)].to_string();
        if mode == 1 {
            let cat = if cat.is_empty() { None } else { Some(cat) };
            spawn(u, async move { curseforge::curseforge_search(query, kind.into(), cat, loader, version, sort, offset as u32).await.map_err(|e| e.0) }, done);
        } else {
            let cats = if cat.is_empty() { vec![] } else { vec![cat] };
            spawn(u, async move { modrinth::modrinth_search(query, kind.into(), cats, loader, version, sort, offset as u32).await.map_err(|e| e.0) }, done);
        }
    }
}

fn hit_row(h: &Value, horizon: bool) -> ModHit {
    let num = |k: &str| h[k].as_u64().unwrap_or(0);
    if horizon {
        // the chips and the button follow hpaint() and hButton() in mods.js
        let support = s(&h["support"]);
        let (installed, update) = (h["installed"].as_bool().unwrap_or(false), h["update"].as_bool().unwrap_or(false));
        let note = match support.as_str() {
            "builtin" | "ok" => "",
            _ if installed => "",
            "pending" => "In newest build",
            "native" => if h["broken"].as_bool().unwrap_or(false) { "Doesn't build yet" } else { "Next build" },
            "code" => "Not supported",
            "version" => "No 26.4.1 version",
            "other" => "Not installable",
            _ => "Unavailable",
        };
        let mut tags: Vec<SharedString> = vec![];
        if num("stars") > 0 { tags.push(format!("\u{2605} {}", data::fmt_num(num("stars"))).into()); }
        if !s(&h["version"]).is_empty() { tags.push(s(&h["version"]).into()); }
        let kind = match s(&h["kind"]).as_str() { "native-mod" => "Native", "resourcepack" => "Resource pack", "shader" | "shaderpack" => "Shader pack", _ => "" };
        if support == "builtin" { tags.push("Built in".into()); } else if !kind.is_empty() { tags.push(kind.into()); }
        let up = s(&h["updated"]);
        if !up.is_empty() { tags.push(format!("Updated {}", days_ago(&up).unwrap_or(up)).into()); }
        tags.extend(h["categories"].as_array().into_iter().flatten().take(2).map(|c| SharedString::from(s(c))));
        let authors: Vec<String> = h["authors"].as_array().into_iter().flatten().map(s).collect();
        ModHit {
            id: s(&h["id"]).into(),
            name: s(&h["name"]).into(),
            author: if authors.is_empty() { "unknown".into() } else { authors.join(", ").into() },
            summary: s(&h["summary"]).into(),
            downloads: data::fmt_num(num("downloads")).into(),
            tags: m(tags),
            fresh: h["new"].as_bool().unwrap_or(false),
            icon: Image::default(),
            installed: installed && !update,
            update: installed && update,
            switch: support == "builtin",
            on: h["on"].as_bool().unwrap_or(false),
            busy: false,
            note: note.into(),
        }
    } else {
        ModHit {
            id: s(&h["project_id"]).into(),
            name: s(&h["title"]).into(),
            author: s(&h["author"]).into(),
            summary: s(&h["description"]).into(),
            downloads: data::fmt_num(num("downloads")).into(),
            tags: m(h["display_categories"].as_array().into_iter().flatten().take(3).map(|c| SharedString::from(s(c))).collect()),
            fresh: false,
            icon: Image::default(),
            installed: false,
            update: false,
            switch: false,
            on: false,
            busy: false,
            note: "".into(),
        }
    }
}

/// "2026-11-02T10:00:00Z" -> "today", "12d ago", "3mo ago", "1y ago" (ago() in mods.js)
fn days_ago(date: &str) -> Option<String> {
    let p: Vec<i64> = date.get(..10)?.split('-').map(|x| x.parse().ok()).collect::<Option<_>>()?;
    let (y, mo, d) = (*p.first()?, *p.get(1)?, *p.get(2)?);
    // days since 1970-01-01 (Howard Hinnant's days_from_civil)
    let y2 = if mo <= 2 { y - 1 } else { y };
    let era = y2.div_euclid(400);
    let yoe = y2 - era * 400;
    let doy = (153 * (mo + if mo > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let then = era * 146097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719468;
    let now = (std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).ok()?.as_secs() / 86400) as i64;
    let days = now - then;
    Some(if days < 1 { "today".into() } else if days < 31 { format!("{days}d ago") } else if days < 365 { format!("{}mo ago", days / 30) } else { format!("{}y ago", days / 365) })
}

/// Show the hits from `start` on (earlier rows stay), then load their icons.
fn show_hits(u: &AppWindow, start: usize, req: u64) {
    let (hits, horizon) = st(|s| (s.hits.clone(), s.horizon));
    let model = u.get_mod_hits();
    let vm = model.as_any().downcast_ref::<VecModel<ModHit>>();
    let rows: Vec<ModHit> = hits[start..].iter().map(|h| hit_row(h, horizon)).collect();
    match vm {
        Some(vm) if start > 0 && vm.row_count() == start => { for r in rows { vm.push(r); } }
        _ => u.set_mod_hits(m(hits.iter().map(|h| hit_row(h, horizon)).collect())),
    }
    let urls: Vec<(usize, String)> = hits.iter().enumerate().skip(start)
        .map(|(n, h)| (n, s(if horizon { &h["icon"] } else { &h["icon_url"] }))).filter(|(_, u)| !u.is_empty()).collect();
    for chunk in urls.chunks(5).map(|c| c.to_vec()) {
        thread(u, move || chunk.into_iter().filter_map(|(n, url)| data::picture(&url, 116).map(|p| (n, p))).collect::<Vec<_>>(), move |u, pics| {
            if st(|s| s.request) != req { return; }
            let model = u.get_mod_hits();
            for (n, px) in pics {
                if let Some(mut r) = model.row_data(n) { r.icon = Image::from_rgba8(px); model.set_row_data(n, r); }
            }
        });
    }
}

fn mod_install(u: &AppWindow, n: usize) {
    let Some(inst) = mod_inst(u) else { return };
    let (hit, horizon) = st(|s| (s.hits.get(n).cloned(), s.horizon));
    let Some(hit) = hit else { return };
    let model = u.get_mod_hits();
    if let Some(mut r) = model.row_data(n) { r.busy = true; model.set_row_data(n, r); }
    let req = st(|s| s.request);
    let modpack = u.get_mod_tab() == 3 && inst.loader != "rust";
    let pid = s(if horizon { &hit["id"] } else { &hit["project_id"] });
    install_project(u, inst, horizon, u.get_mod_source() == 1, modpack, pid, None, move |u, ok| {
        if st(|s| s.request) != req { return; }
        let model = u.get_mod_hits();
        if let Some(mut r) = model.row_data(n) { r.busy = false; r.installed = ok; model.set_row_data(n, r); }
    });
}

/// Installs a project (a `version` of it, or the newest that fits) into `inst`, or makes an instance from a modpack;
/// says how it went, then calls `done` with whether it worked (quickInstall in mods.js).
fn install_project(u: &AppWindow, inst: instances::Instance, horizon: bool, cf: bool, modpack: bool, pid: String, version: Option<String>, done: impl FnOnce(&AppWindow, bool) + Send + 'static) {
    if horizon {
        spawn(u, horizon_mods::horizon_install(inst.id, pid), move |u, r| match r {
            Ok(name) => { toast(u, &format!("Installed {name}. It is switched on: start the game to use it."), 1); done(u, true); }
            Err(e) => { toast(u, &e.0, 2); done(u, false); }
        });
    } else if modpack && cf {
        let file = version.and_then(|v| v.parse::<u64>().ok());
        spawn(u, curseforge::curseforge_install_modpack(app().clone(), pid, file), move |u, r| match r {
            Ok(v) => {
                reload_instances(u);
                let (name, skipped) = (s(&v["instance"]["name"]), v["skipped"].as_array().map(|a| a.len()).unwrap_or(0));
                toast(u, &if skipped > 0 {
                    format!("Created instance \"{name}\". {skipped} file{} could not be downloaded because their authors forbid it: see vesper-missing-mods.txt in the instance folder.", if skipped > 1 { "s" } else { "" })
                } else { format!("Created instance \"{name}\". Press Play to finish setup.") }, 1);
                done(u, true);
            }
            Err(e) => { toast(u, &e.0, 2); done(u, false); }
        });
    } else if modpack {
        spawn(u, modrinth::modrinth_install_modpack(app().clone(), pid, version), move |u, r| match r {
            Ok(i) => { reload_instances(u); toast(u, &format!("Created instance \"{}\". Press Play to finish setup.", i.name), 1); done(u, true); }
            Err(e) => { toast(u, &e.0, 2); done(u, false); }
        });
    } else {
        let id = inst.id;
        spawn(u, async move {
            if cf { curseforge::curseforge_install(app().clone(), id, pid, version.and_then(|v| v.parse().ok())).await } else { modrinth::modrinth_install(app().clone(), id, pid, version).await }
        }, move |u, r| match r {
            Ok(names) => {
                let msg = if names.len() > 1 {
                    format!("Installed {} and {} required {}", names[names.len() - 1], names.len() - 1, if names.len() == 2 { "dependency" } else { "dependencies" })
                } else {
                    format!("Installed {}", names.first().cloned().unwrap_or_else(|| "content".into()))
                };
                toast(u, &msg, 1);
                done(u, true);
            }
            Err(e) => { toast(u, &e.0, 2); done(u, false); }
        });
    }
}

// ---------- a project's details window (openProject / openHorizon in mods.js) ----------

/// The loaders whose mods run on each instance loader (LOADER_COMPAT in mods.js).
fn loader_compat(loader: &str) -> &'static [&'static str] {
    match loader { "fabric" => &["fabric"], "quilt" => &["quilt", "fabric"], "forge" => &["forge"], "neoforge" => &["neoforge"], _ => &[] }
}

/// Opens the details window with nothing in it yet but the picture; what comes back for an older one is dropped.
fn empty_project(u: &AppWindow, icon: Image) {
    st(|s| { s.proj_token += 1; s.proj_versions.clear(); });
    u.set_proj_loading(true);
    u.set_proj_tab(0);
    u.set_proj_icon(icon);
    u.set_proj_title("".into());
    u.set_proj_summary("".into());
    u.set_proj_note("".into());
    u.set_proj_by("".into());
    u.set_proj_chips(m(vec![]));
    u.set_proj_desc(m(vec![]));
    u.set_proj_gallery(m(vec![]));
    u.set_proj_versions(m(vec![]));
    u.set_proj_changelog(m(vec![]));
    u.set_proj_open(true);
}

/// Opens the window for hit `n` of the Mod Library list and loads the project.
fn open_project(u: &AppWindow, n: usize) {
    let Some(inst) = mod_inst(u) else { return };
    let (hit, horizon) = st(|s| (s.hits.get(n).cloned(), s.horizon));
    let Some(hit) = hit else { return };
    let cf = u.get_mod_source() == 1;
    let pid = s(if horizon { &hit["id"] } else { &hit["project_id"] });
    let token = st(|s| { s.proj = Some((inst.clone(), horizon, cf, false, pid.clone(), n)); s.bed_proj = None; s.proj_token + 1 });
    empty_project(u, u.get_mod_hits().row_data(n).map(|r| r.icon).unwrap_or_default());
    let fresh = move || st(|s| s.proj_token) == token;
    if horizon {
        spawn(u, horizon_mods::horizon_project(inst.id, pid), move |u, r| {
            if !fresh() { return; }
            match r { Ok(p) => show_horizon_project(u, &p, token), Err(e) => { u.set_proj_open(false); toast(u, &e.0, 2); } }
        });
    } else {
        spawn(u, async move {
            if cf {
                let r = curseforge::curseforge_project(pid).await.map_err(|e| e.0)?;
                Ok((r["project"].clone(), r["versions"].as_array().cloned().unwrap_or_default()))
            } else {
                futures_util::future::try_join(modrinth::modrinth_project(pid.clone()), modrinth::modrinth_versions(pid)).await.map_err(|e| e.0)
            }
        }, move |u, r: Result<(Value, Vec<Value>), String>| {
            if !fresh() { return; }
            match r { Ok((p, vs)) => show_project(u, &p, vs, token), Err(e) => { u.set_proj_open(false); toast(u, &e, 2); } }
        });
    }
}

fn show_project(u: &AppWindow, p: &Value, vs: Vec<Value>, token: u64) {
    let Some((inst, _, cf, _, pid, n)) = st(|s| s.proj.clone()) else { return };
    let ptype = s(&p["project_type"]);
    let modpack = ptype == "modpack" && inst.loader != "rust";
    st(|s| if let Some(pr) = s.proj.as_mut() { pr.3 = modpack; });
    let allowed = loader_compat(&inst.loader);
    let strs = |v: &Value| -> Vec<String> { v.as_array().into_iter().flatten().map(s).collect() };
    let fits = |v: &Value| (inst.loader == "rust" && ptype != "mod")
        || (strs(&v["game_versions"]).contains(&inst.mc_version) && (ptype != "mod" || strs(&v["loaders"]).iter().any(|l| allowed.contains(&l.as_str()))));
    u.set_proj_title(s(&p["title"]).into());
    u.set_proj_summary(s(&p["description"]).into());
    let mut chips = vec![format!("{} downloads", data::fmt_num(p["downloads"].as_u64().unwrap_or(0)))];
    if cf { chips.push("CurseForge".into()); } else if !s(&p["license"]["id"]).is_empty() { chips.push(s(&p["license"]["id"])); }
    u.set_proj_chips(m(chips.into_iter().map(SharedString::from).collect()));
    u.set_proj_install_label(if ptype == "modpack" { "Install as instance" } else { "Install" }.into());
    let installed = u.get_mod_hits().row_data(n).is_some_and(|r| r.installed && r.id.as_str() == pid);
    u.set_proj_can_install(true);
    u.set_proj_busy(false);
    u.set_proj_done(installed);
    u.set_proj_switch(false);
    u.set_proj_has_page(false);
    u.set_proj_tabs(m(["Description", "Gallery", "Versions", "Changelog"].into_iter().map(SharedString::from).collect()));
    u.set_proj_desc(m(to_paras(&s(&p["body"]))));
    let vs: Vec<Value> = vs.into_iter().take(60).collect();
    u.set_proj_versions(m(vs.iter().map(|v| {
        let ok = fits(v);
        let games = strs(&v["game_versions"]);
        let last3 = games[games.len().saturating_sub(3)..].join(", ");
        VerRow {
            name: s(&v["name"]).into(),
            kind: s(&v["version_type"]).into(),
            detail: format!("{}, {last3}, {}{}", s(&v["version_number"]), strs(&v["loaders"]).join(", "), if ok { "" } else { " (not compatible with this instance)" }).into(),
            line: "".into(),
            dim: !ok,
            can_install: ptype == "modpack" || ok,
            busy: false,
            done: false,
        }
    }).collect()));
    let mut log = vec![];
    for v in vs.iter().filter(|v| !s(&v["changelog"]).trim().is_empty()).take(12) {
        log.push(Para { text: s(&v["name"]).into(), kind: 5 });
        log.extend(to_paras(&s(&v["changelog"])));
    }
    u.set_proj_changelog(m(log));
    st(|s| s.proj_versions = vs.iter().map(|v| s_id(v)).collect());
    let gallery: Vec<(String, String)> = p["gallery"].as_array().into_iter().flatten().map(|g| (s(&g["url"]), s(&g["title"]))).filter(|g| !g.0.is_empty()).take(24).collect();
    u.set_proj_gallery(m(gallery.iter().map(|g| Pic { image: Image::default(), title: g.1.clone().into() }).collect()));
    u.set_proj_loading(false);
    load_gallery(u, gallery.into_iter().map(|g| g.0).collect(), token);
}

/// A version's id as text (CurseForge's are numbers).
fn s_id(v: &Value) -> String { v["id"].as_str().map(String::from).unwrap_or_else(|| v["id"].to_string()) }

/// The gallery's pictures, three at a time, into the window if it still shows the same project.
fn load_gallery(u: &AppWindow, urls: Vec<String>, token: u64) {
    let urls: Vec<(usize, String)> = urls.into_iter().enumerate().collect();
    for chunk in urls.chunks(3).map(|c| c.to_vec()) {
        thread(u, move || chunk.into_iter().filter_map(|(n, url)| data::picture(&url, 640).map(|p| (n, p))).collect::<Vec<_>>(), move |u, pics| {
            if st(|s| s.proj_token) != token { return; }
            let model = u.get_proj_gallery();
            for (n, px) in pics { if let Some(mut r) = model.row_data(n) { r.image = Image::from_rgba8(px); model.set_row_data(n, r); } }
        });
    }
}

/// The Horizon library's window: chips, notes, screenshots, description and the newest versions (openHorizon).
fn show_horizon_project(u: &AppWindow, p: &Value, token: u64) {
    let num = |k: &str| p[k].as_u64().unwrap_or(0);
    u.set_proj_title(s(&p["name"]).into());
    u.set_proj_summary(s(&p["summary"]).into());
    let mut chips: Vec<String> = vec![];
    if p["new"].as_bool().unwrap_or(false) { chips.push("New".into()); }
    chips.push(format!("{} downloads", data::fmt_num(num("downloads"))));
    if num("stars") > 0 { chips.push(format!("\u{2605} {}", data::fmt_num(num("stars")))); }
    for k in ["version", "license"] { if !s(&p[k]).is_empty() { chips.push(s(&p[k])); } }
    if p["signed"].as_bool().unwrap_or(false) { chips.push("Signed".into()); }
    if !s(&p["updated"]).is_empty() { chips.push(format!("Updated {}", days_ago(&s(&p["updated"])).unwrap_or_else(|| s(&p["updated"])))); }
    chips.extend(p["tags"].as_array().into_iter().flatten().take(2).map(s));
    u.set_proj_chips(m(chips.into_iter().map(SharedString::from).collect()));
    // the button follows hButton() in mods.js, like the list's
    let row = hit_row(p, true);
    u.set_proj_switch(row.switch);
    u.set_proj_on(row.on);
    u.set_proj_install_label(if row.note != "" { row.note.clone() } else if row.update { "Update".into() } else { "Install".into() });
    u.set_proj_can_install(row.note == "");
    u.set_proj_done(row.installed);
    u.set_proj_busy(false);
    u.set_proj_has_page(!s(&p["page"]).is_empty());
    let support = s(&p["support"]);
    let mut note = match support.as_str() {
        "builtin" => "Built into your game. Switch it on or off with the switch above; a change applies the next time you start the game.".to_string(),
        "native" | "pending" => "Native mods are compiled into the game when Vesper's client is built, and the client is rebuilt every week with every native mod in the library that works on that week's Horizon. This one will be in a later build.".to_string(),
        _ => String::new(),
    };
    if p["broken"].as_bool().unwrap_or(false) {
        if !note.is_empty() { note.push_str("\n\n"); }
        note.push_str("The registry found that this mod does not apply on the newest Horizon, so it is probably missing from the build until its author updates it.");
    }
    u.set_proj_note(note.into());
    let shots: Vec<String> = p["screenshots"].as_array().into_iter().flatten().map(s).collect();
    let mut tabs = vec!["Description"];
    if !shots.is_empty() { tabs.push("Gallery"); }
    tabs.push("Versions");
    u.set_proj_tabs(m(tabs.into_iter().map(SharedString::from).collect()));
    let desc = s(&p["description"]);
    let desc = if desc.trim().is_empty() { s(&p["summary"]) } else { desc };
    u.set_proj_desc(m(to_paras(&desc)));
    let names: Vec<String> = p["authors"].as_array().into_iter().flatten().map(s).collect();
    let owners: Vec<String> = p["owners"].as_array().into_iter().flatten().map(s).collect();
    let who = if names.is_empty() { owners.join(", ") } else { names.join(", ") };
    u.set_proj_by(if who.is_empty() { String::new() } else if s(&p["source"]).is_empty() { format!("By {who}") } else { format!("By {who} \u{b7} source: {}", s(&p["source"])) }.into());
    u.set_proj_versions(m(p["versions"].as_array().into_iter().flatten().map(|v| {
        let mut detail = s(&v["game"]);
        for (k, pre) in [("side", ", "), ("published", ", ")] { if !s(&v[k]).is_empty() { detail.push_str(pre); detail.push_str(&s(&v[k])); } }
        if v["taken_down"].as_bool().unwrap_or(false) { detail.push_str(", taken down"); }
        if v["broken"].as_bool().unwrap_or(false) { detail.push_str(", does not build on the newest Horizon"); }
        let line: String = s(&v["changelog"]).lines().next().unwrap_or("").chars().take(160).collect();
        VerRow { name: s(&v["version"]).into(), kind: "".into(), detail: detail.into(), line: line.into(), dim: false, can_install: false, busy: false, done: false }
    }).collect()));
    u.set_proj_changelog(m(vec![]));
    u.set_proj_gallery(m(shots.iter().map(|_| Pic { image: Image::default(), title: "".into() }).collect()));
    let page = s(&p["page"]);
    st(|st| st.proj_page = page);
    u.set_proj_loading(false);
    load_gallery(u, shots, token);
}

/// The window's own Install button, or a version's (`ver`).
fn project_install(u: &AppWindow, ver: Option<usize>) {
    let token = st(|s| s.proj_token);
    let version = ver.and_then(|i| st(|s| s.proj_versions.get(i).cloned()));
    let set_row = move |u: &AppWindow, busy: bool, done: bool| {
        if let Some(i) = ver {
            let model = u.get_proj_versions();
            if let Some(mut r) = model.row_data(i) { r.busy = busy; r.done = done; model.set_row_data(i, r); }
        } else { u.set_proj_busy(busy); u.set_proj_done(done); }
    };
    if let Some((pid, n)) = st(|s| s.bed_proj.clone()) {
        set_row(u, true, false);
        return bed_install_id(u, pid, version.and_then(|v| v.parse().ok()), n, move |u, ok| if st(|s| s.proj_token) == token { set_row(u, false, ok); });
    }
    let Some((inst, horizon, cf, modpack, pid, n)) = st(|s| s.proj.clone()) else { return };
    let req = st(|s| s.request);
    set_row(u, true, false);
    install_project(u, inst, horizon, cf, modpack, pid, version, move |u, ok| {
        if st(|s| s.proj_token) == token { set_row(u, false, ok); }
        // the list's row shows it too
        if ok && st(|s| s.request) == req {
            let model = u.get_mod_hits();
            if let Some(mut r) = model.row_data(n) { r.installed = true; r.update = false; model.set_row_data(n, r); }
        }
    });
}

/// Markdown or HTML (Modrinth and CurseForge descriptions, changelogs) as plain paragraphs, headings, list items and
/// code: pictures, badges and link addresses are left out, since the window shows text only (md() in util.js).
pub fn to_paras(src: &str) -> Vec<Para> {
    let mut text = src.replace("\r\n", "\n");
    // comments, then HTML: block ends become line breaks, list items and headings become their markdown
    while let (Some(a), Some(b)) = (text.find("<!--"), text.find("-->")) { if b < a { break; } text.replace_range(a..b + 3, ""); }
    if text.contains('<') {
        let mut out = String::with_capacity(text.len());
        let mut rest = text.as_str();
        while let Some(i) = rest.find('<') {
            out.push_str(&rest[..i]);
            let Some(j) = rest[i..].find('>') else { out.push_str(&rest[i..]); rest = ""; break };
            let tag = rest[i + 1..i + j].trim().to_ascii_lowercase();
            let name: String = tag.trim_start_matches('/').chars().take_while(|c| c.is_ascii_alphanumeric()).collect();
            let closing = tag.starts_with('/');
            match name.as_str() {
                "br" => out.push('\n'),
                "p" | "div" | "table" | "tr" | "ul" | "ol" | "blockquote" | "center" | "details" | "summary" => out.push_str("\n\n"),
                "li" if !closing => out.push_str("\n- "),
                "h1" if !closing => out.push_str("\n\n# "),
                "h2" | "h3" if !closing => out.push_str("\n\n## "),
                "h4" | "h5" | "h6" if !closing => out.push_str("\n\n### "),
                "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "li" => out.push_str("\n\n"),
                "td" | "th" => out.push(' '),
                "pre" => out.push_str("\n```\n"),
                _ => {}
            }
            rest = &rest[i + j + 1..];
        }
        out.push_str(rest);
        text = out;
    }
    for (a, b) in [("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&apos;", "'"), ("&mdash;", "\u{2014}"), ("&ndash;", "\u{2013}"), ("&hellip;", "\u{2026}"), ("&amp;", "&")] {
        text = text.replace(a, b);
    }
    let mut out: Vec<Para> = vec![];
    let mut para = String::new();
    let flush = |para: &mut String, out: &mut Vec<Para>| {
        let t = para.split_whitespace().collect::<Vec<_>>().join(" ");
        if !t.is_empty() { out.push(Para { text: t.into(), kind: 0 }); }
        para.clear();
    };
    let mut code: Option<String> = None;
    for line in text.lines() {
        let l = line.trim();
        if l.starts_with("```") {
            match code.take() {
                Some(c) => { if !c.trim().is_empty() { out.push(Para { text: c.trim_end().into(), kind: 4 }); } }
                None => { flush(&mut para, &mut out); code = Some(String::new()); }
            }
            continue;
        }
        if let Some(c) = code.as_mut() { c.push_str(line); c.push('\n'); continue; }
        if l.is_empty() || l.chars().all(|c| matches!(c, '-' | '=' | '*' | '_' | '|' | ':' | ' ')) { flush(&mut para, &mut out); continue; }
        if l.starts_with('#') {
            flush(&mut para, &mut out);
            let level = l.chars().take_while(|&c| c == '#').count();
            let t = inline_md(l.trim_start_matches('#').trim());
            if !t.is_empty() { out.push(Para { text: t.into(), kind: if level <= 1 { 1 } else { 2 } }); }
            continue;
        }
        let bullet = ["- ", "* ", "+ "].iter().find_map(|b| l.strip_prefix(b))
            .or_else(|| { let d = l.chars().take_while(|c| c.is_ascii_digit()).count(); if d > 0 { l[d..].strip_prefix(". ").or_else(|| l[d..].strip_prefix(") ")) } else { None } });
        if let Some(b) = bullet {
            flush(&mut para, &mut out);
            let t = inline_md(b.trim());
            if !t.is_empty() { out.push(Para { text: t.into(), kind: 3 }); }
            continue;
        }
        let clean = inline_md(l.trim_start_matches('>').trim()).replace('|', " ");
        if clean.is_empty() { continue; }
        if !para.is_empty() { para.push(' '); }
        para.push_str(&clean);
    }
    flush(&mut para, &mut out);
    if let Some(c) = code { if !c.trim().is_empty() { out.push(Para { text: c.trim_end().into(), kind: 4 }); } }
    out.truncate(400);
    out
}

/// One line's inline markdown as plain text: pictures dropped, links keep their words, emphasis marks removed.
fn inline_md(l: &str) -> String {
    let mut s = String::with_capacity(l.len());
    let c: Vec<char> = l.chars().collect();
    let mut i = 0;
    // the index just after the `)` that closes a `(` at `from`, if any
    let close = |from: usize| -> Option<usize> { let mut d = 0; for (k, &ch) in c.iter().enumerate().skip(from) { if ch == '(' { d += 1; } if ch == ')' { d -= 1; if d == 0 { return Some(k + 1); } } } None };
    while i < c.len() {
        if c[i] == '!' && c.get(i + 1) == Some(&'[') {
            // a picture, perhaps inside a link: skip it
            if let Some(e) = c[i..].iter().position(|&x| x == ']').map(|p| p + i) {
                if c.get(e + 1) == Some(&'(') { if let Some(k) = close(e + 1) { i = k; continue; } }
            }
        }
        if c[i] == '[' {
            if let Some(e) = c[i..].iter().position(|&x| x == ']').map(|p| p + i) {
                if c.get(e + 1) == Some(&'(') {
                    if let Some(k) = close(e + 1) { s.push_str(&inline_md(&c[i + 1..e].iter().collect::<String>())); i = k; continue; }
                }
            }
        }
        match c[i] {
            '*' | '`' | '~' => {}
            '_' if i == 0 || i + 1 == c.len() || !c[i - 1].is_alphanumeric() || !c[i + 1].is_alphanumeric() => {}
            ch => s.push(ch),
        }
        i += 1;
    }
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// A built-in native mod's switch (hNative in mods.js).
fn native_toggle(u: &AppWindow, n: usize) {
    let (Some(inst), Some(hit)) = (mod_inst(u), st(|s| s.hits.get(n).cloned())) else { return };
    match horizon_mods::horizon_native_toggle(inst.id, s(&hit["id"])) {
        Ok(on) => {
            st(|s| if let Some(h) = s.hits.get_mut(n) { h["on"] = json!(on); });
            let model = u.get_mod_hits();
            if let Some(mut r) = model.row_data(n) { r.on = on; model.set_row_data(n, r); }
            toast(u, if on { "On. It loads the next time you start the game." } else { "Off. It stays off the next time you start the game." }, 1);
        }
        Err(e) => { toast(u, &e.0, 2); let model = u.get_mod_hits(); if let Some(r) = model.row_data(n) { model.set_row_data(n, r); } }
    }
}

fn update_game(u: &AppWindow) {
    toast(u, "Updating the game...", 0);
    spawn(u, rust::rust_update_build(app().clone()), |u, r| match r {
        Ok(n) => { toast(u, &format!("Updated. {n} native mod{} now built in.", if n == 1 { " is" } else { "s are" }), 1); mod_search(u, true); }
        Err(e) => toast(u, &e.0, 2),
    });
}

fn load_installed(u: &AppWindow) {
    let Some(inst) = mod_inst(u) else { return };
    u.set_mod_installed_note(format!("Content in {}. Switch a mod off to keep it but stop it loading (a change applies the next time the game starts).", inst.name).into());
    let mut items: Vec<Value> = match modrinth::modrinth_installed(inst.id.clone()) {
        Ok(v) => v.into_iter().map(js).collect(),
        Err(e) => { toast(u, &e.0, 2); vec![] }
    };
    if inst.loader == "rust" {
        let mut front: Vec<Value> = horizon_mods::horizon_builtin(inst.id.clone()).unwrap_or_default();
        front.extend(horizon_mods::horizon_installed(inst.id.clone()).unwrap_or_default());
        front.extend(items);
        items = front;
    }
    let kind_name = |k: &str| match k { "mod" => "Mod", "resourcepack" => "Resource pack", "shader" => "Shader", "shaderpack" => "Shader pack", _ => "Pack" };
    let rows: Vec<InstalledItem> = items.iter().map(|i| {
        let src = s(&i["source"]);
        let kind = s(&i["kind"]);
        let mut sub = match src.as_str() {
            "native" => "Built-in mod".to_string(),
            "horizon" => if kind == "mod" { "Horizon mod".into() } else { format!("Horizon {}", kind_name(&kind).to_lowercase()) },
            "curseforge" => format!("{} (CurseForge)", kind_name(&kind)),
            _ => kind_name(&kind).to_string(),
        };
        let vn = s(&i["version_name"]);
        if !vn.is_empty() { sub = format!("{sub}, {vn}"); }
        InstalledItem {
            title: s(&i["title"]).into(),
            sub: sub.into(),
            icon: Image::default(),
            on: i["enabled"].as_bool().unwrap_or(true),
            can_toggle: i["switch"].as_bool() != Some(false),
            removable: src != "native",
        }
    }).collect();
    let urls: Vec<(usize, String)> = items.iter().enumerate().map(|(n, i)| (n, s(&i["icon"]))).filter(|(_, u)| !u.is_empty()).collect();
    st(|s| s.installed = items);
    u.set_mod_installed(m(rows));
    thread(u, move || urls.into_iter().filter_map(|(n, url)| data::picture(&url, 88).map(|p| (n, p))).collect::<Vec<_>>(), |u, pics| {
        let model = u.get_mod_installed();
        for (n, px) in pics { if let Some(mut r) = model.row_data(n) { r.icon = Image::from_rgba8(px); model.set_row_data(n, r); } }
    });
}

fn installed_act(u: &AppWindow, n: usize, remove: bool) {
    let (Some(inst), Some(i)) = (mod_inst(u), st(|s| s.installed.get(n).cloned())) else { return };
    let (src, pid, kind, file) = (s(&i["source"]), s(&i["project_id"]), s(&i["kind"]), s(&i["filename"]));
    let id = inst.id.clone();
    let r: Result<Option<bool>, error::CmdError> = match (remove, src.as_str()) {
        (false, "native") => horizon_mods::horizon_native_toggle(id, pid).map(Some),
        (false, "horizon") => horizon_mods::horizon_toggle(id, pid).map(Some),
        (false, _) => modrinth::modrinth_toggle(id, kind, file).map(Some),
        (true, "horizon") => horizon_mods::horizon_remove(id, pid).map(|_| None),
        (true, _) => modrinth::modrinth_remove(id, kind, file).map(|_| None),
    };
    match r {
        Ok(Some(on)) => { let model = u.get_mod_installed(); if let Some(mut r) = model.row_data(n) { r.on = on; model.set_row_data(n, r); } }
        Ok(None) => load_installed(u),
        Err(e) => { toast(u, &e.0, 2); load_installed(u); }
    }
}

fn update_all(u: &AppWindow) {
    let Some(inst) = mod_inst(u) else { return };
    toast(u, "Checking for updates...", 0);
    let rust = inst.loader == "rust";
    spawn(u, async move {
        let mut n = modrinth::modrinth_update_all(app().clone(), inst.id.clone()).await.map_err(|e| e.0)?;
        n += curseforge::curseforge_update_all(app().clone(), inst.id.clone()).await.map_err(|e| e.0)?;
        if rust { n += horizon_mods::horizon_update_all(inst.id).await.map_err(|e| e.0)?; }
        Ok::<usize, String>(n)
    }, |u, r| {
        match r {
            Ok(0) => toast(u, "Everything is up to date", 1),
            Ok(n) => toast(u, &format!("Updated {n} item{}", if n > 1 { "s" } else { "" }), 1),
            Err(e) => toast(u, &e, 2),
        }
        load_installed(u);
    });
}

// ---------- Bedrock (src/js/views/bedrock.js) ----------

const BED_KINDS: [&str; 6] = ["addon", "texture", "vibrant", "map", "skin", "script"];
const BED_SORTS: [&str; 5] = ["popularity", "downloads", "updated", "newest", "name"];
const BED_NONE: &str = "Nothing here yet. Browse the tabs above, or add a .mcpack, .mcaddon or .mcworld file you have.";

/// A Bedrock instance is chosen in the Mod Library, or the player says the game is there now.
fn bed_check(u: &AppWindow) {
    spawn(u, bedrock::bedrock_info(), |u, r| {
        let v = r.unwrap_or_default();
        let have = v["installed"] == true;
        u.set_bed_have(have);
        if have && (u.get_bed_tab() == 6 || st(|s| s.bed_hits.is_empty())) { bed_search(u, true); }
    });
}

fn bed_act(u: &AppWindow, act: &str) {
    match act {
        "store" => spawn(u, bedrock::bedrock_store(app().clone()), |u, r| if let Err(e) = r { toast(u, &e.0, 2); }),
        "again" => bed_check(u),
        "search" => {
            let w = u.as_weak();
            st(|s| s.bed_timer.start(TimerMode::SingleShot, Duration::from_millis(300), move || { if let Some(u) = w.upgrade() { bed_search(&u, true); } }));
        }
        "more" => bed_search(u, false),
        "folder" => bed_folder(u, ""),
        "add" => {
            let Some(path) = rfd::FileDialog::new().add_filter("Bedrock packs and worlds", &["mcpack", "mcaddon", "mcworld", "mctemplate", "zip"]).pick_file() else { return };
            toast(u, "Adding...", 0);
            spawn(u, bedrock::bedrock_import(path.to_string_lossy().into_owned()), |u, r| {
                match r { Ok(p) => bed_tell(u, &js(p)), Err(e) => toast(u, &e.0, 2) }
                bed_search(u, true);
            });
        }
        "update" => {
            toast(u, "Checking for updates...", 0);
            spawn(u, bedrock::bedrock_update_all(app().clone()), |u, r| {
                match r {
                    Ok(0) => toast(u, "Everything is up to date", 1),
                    Ok(n) => toast(u, &format!("Updated {n} item{}", if n > 1 { "s" } else { "" }), 1),
                    Err(e) => toast(u, &e.0, 2),
                }
                bed_search(u, true);
            });
        }
        _ => {}
    }
}

fn bed_folder(u: &AppWindow, kind: &str) {
    spawn(u, bedrock::bedrock_open_folder(app().clone(), kind.into()), |u, r| if let Err(e) = r { toast(u, &e.0, 2); });
}

fn bed_categories(u: &AppWindow, list: &[(String, String)]) {
    u.set_bed_categories(m(std::iter::once("All categories".into()).chain(list.iter().map(|c| SharedString::from(c.1.as_str()))).collect()));
}

fn bed_search(u: &AppWindow, reset: bool) {
    let tab = u.get_bed_tab().clamp(0, 6) as usize;
    if tab == 6 { return bed_load_installed(u); }
    let kind = BED_KINDS[tab];
    if st(|s| s.bed_kind.replace(tab)) != Some(tab) {
        u.set_bed_category(0);
        bed_categories(u, &[]);
        if let Some(list) = st(|s| s.bed_cats.get(&tab).cloned()) { bed_categories(u, &list); } else {
            spawn(u, bedrock::bedrock_categories(kind.into()), move |u, r| {
                let list: Vec<(String, String)> = r.unwrap_or_default().iter().map(|c| (s(&c["id"]), s(&c["name"]))).collect();
                if list.is_empty() { return; }
                if st(|s| s.bed_kind) == Some(tab) { bed_categories(u, &list); }
                st(|s| s.bed_cats.insert(tab, list));
            });
        }
    }
    let (req, offset) = st(|s| {
        s.bed_request += 1;
        if reset { s.bed_hits.clear(); }
        (s.bed_request, s.bed_hits.len())
    });
    if reset { u.set_bed_hits(m(vec![])); u.set_bed_count("".into()); u.set_bed_more(false); }
    u.set_bed_loading(true);
    let n = u.get_bed_category();
    let cat = if n > 0 { st(|s| s.bed_cats.get(&tab).and_then(|c| c.get(n as usize - 1)).map(|c| c.0.clone())) } else { None };
    let sort = BED_SORTS[u.get_bed_sort().clamp(0, 4) as usize];
    spawn(u, bedrock::bedrock_search(u.get_bed_query().into(), kind.into(), cat, sort.into(), offset as u32), move |u, r| {
        if st(|s| s.bed_request) != req { return; }
        u.set_bed_loading(false);
        let v = match r { Ok(v) => v, Err(e) => return u.set_bed_empty(format!("Could not reach CurseForge: {}", e.0).into()) };
        let new: Vec<Value> = v["hits"].as_array().cloned().unwrap_or_default();
        let total = v["total_hits"].as_u64().unwrap_or(0) as usize;
        let mut rows: Vec<ModHit> = u.get_bed_hits().iter().collect();
        rows.extend(new.iter().map(|h| hit_row(h, false)));
        u.set_bed_hits(m(rows));
        let urls: Vec<(usize, String)> = new.iter().enumerate().map(|(i, h)| (offset + i, s(&h["icon_url"]))).filter(|(_, u)| !u.is_empty()).collect();
        let more = !new.is_empty() && offset + new.len() < total;
        st(|s| { s.bed_hits.extend(new); s.bed_total = total; });
        u.set_bed_count(if total == 0 { String::new() } else { format!("{} results", data::fmt_num(total as u64)) }.into());
        u.set_bed_more(more);
        u.set_bed_empty("Nothing found. Try another search or category.".into());
        for chunk in urls.chunks(5).map(|c| c.to_vec()) {
            thread(u, move || chunk.into_iter().filter_map(|(n, url)| data::picture(&url, 116).map(|p| (n, p))).collect::<Vec<_>>(), move |u, pics| {
                if st(|s| s.bed_request) != req { return; }
                let model = u.get_bed_hits();
                for (n, px) in pics { if let Some(mut r) = model.row_data(n) { r.icon = Image::from_rgba8(px); model.set_row_data(n, r); } }
            });
        }
    });
}

/// What was put where, and how to use it (tell() in bedrock.js).
fn bed_tell(u: &AppWindow, placed: &Value) {
    let all = placed.as_array().cloned().unwrap_or_default();
    let has = |k: &str| all.iter().any(|p| p["kind"] == k);
    let first = all.first().map(|p| s(&p["name"])).unwrap_or_default();
    let names = if all.len() > 1 { format!("{first} and {} more", all.len() - 1) } else { first };
    let how = if has("world") { "It is in your worlds." } else if has("template") { "Create a new world from it in the game." } else if has("skin") { "Pick it in the Dressing Room." }
        else if has("behavior") { "Turn it on in a world's settings, under Behavior Packs." } else { "Turn it on in Settings, under Global Resources." };
    toast(u, &format!("{} {names}. {how}", if all.iter().any(|p| p["replaced"] == true) { "Updated" } else { "Installed" }), 1);
}

fn bed_install_id(u: &AppWindow, pid: String, file: Option<u64>, n: usize, done: impl FnOnce(&AppWindow, bool) + Send + 'static) {
    let req = st(|s| s.bed_request);
    let row = move |u: &AppWindow, busy: bool, ok: bool| {
        if st(|s| s.bed_request) != req { return; }
        let model = u.get_bed_hits();
        if let Some(mut r) = model.row_data(n) { r.busy = busy; r.installed |= ok; model.set_row_data(n, r); }
    };
    row(u, true, false);
    spawn(u, bedrock::bedrock_install(app().clone(), pid, file), move |u, r| {
        let ok = r.is_ok();
        match r { Ok(p) => bed_tell(u, &js(p)), Err(e) => toast(u, &e.0, 2) }
        row(u, false, ok);
        done(u, ok);
    });
}

fn bed_install(u: &AppWindow, n: usize) {
    if let Some(h) = st(|s| s.bed_hits.get(n).cloned()) { bed_install_id(u, s(&h["project_id"]), None, n, |_, _| {}); }
}

fn bed_open(u: &AppWindow, n: usize) {
    let Some(h) = st(|s| s.bed_hits.get(n).cloned()) else { return };
    let pid = s(&h["project_id"]);
    let row = u.get_bed_hits().row_data(n);
    let installed = row.as_ref().is_some_and(|r| r.installed);
    st(|s| s.bed_proj = Some((pid.clone(), n)));
    empty_project(u, row.map(|r| r.icon).unwrap_or_default());
    let token = st(|s| s.proj_token);
    spawn(u, curseforge::curseforge_project(pid), move |u, r| {
        if st(|s| s.proj_token) != token { return; }
        let v = match r { Ok(v) => v, Err(e) => { u.set_proj_open(false); return toast(u, &e.0, 2); } };
        let (p, vs) = (&v["project"], v["versions"].as_array().cloned().unwrap_or_default());
        u.set_proj_title(s(&p["title"]).into());
        u.set_proj_summary(s(&p["description"]).into());
        u.set_proj_chips(m(vec![format!("{} downloads", data::fmt_num(p["downloads"].as_u64().unwrap_or(0))).into(), "CurseForge".into()]));
        u.set_proj_install_label("Install".into());
        u.set_proj_can_install(true);
        u.set_proj_busy(false);
        u.set_proj_done(installed);
        u.set_proj_switch(false);
        u.set_proj_has_page(false);
        u.set_proj_tabs(m(["Description", "Gallery", "Versions"].into_iter().map(SharedString::from).collect()));
        u.set_proj_desc(m(to_paras(&s(&p["body"]))));
        u.set_proj_versions(m(vs.iter().map(|v| {
            let games: Vec<String> = v["game_versions"].as_array().into_iter().flatten().map(s).collect();
            let last3 = games[games.len().saturating_sub(3)..].join(", ");
            let file = s(&v["version_number"]);
            VerRow { name: s(&v["name"]).into(), kind: s(&v["version_type"]).into(), detail: if last3.is_empty() { file } else { format!("{file}, for {last3}") }.into(), line: "".into(), dim: false, can_install: true, busy: false, done: false }
        }).collect()));
        st(|s| s.proj_versions = vs.iter().map(s_id).collect());
        let gallery: Vec<(String, String)> = p["gallery"].as_array().into_iter().flatten().map(|g| (s(&g["url"]), s(&g["title"]))).filter(|g| !g.0.is_empty()).take(24).collect();
        u.set_proj_gallery(m(gallery.iter().map(|g| Pic { image: Image::default(), title: g.1.clone().into() }).collect()));
        u.set_proj_loading(false);
        load_gallery(u, gallery.into_iter().map(|g| g.0).collect(), token);
    });
}

fn bed_load_installed(u: &AppWindow) {
    let req = st(|s| { s.bed_request += 1; s.bed_kind = None; s.bed_hits.clear(); s.bed_request });
    u.set_bed_hits(m(vec![]));
    u.set_bed_loading(true);
    spawn(u, bedrock::bedrock_installed(), move |u, r| {
        if st(|s| s.bed_request) != req { return; }
        u.set_bed_loading(false);
        u.set_bed_empty(match &r { Ok(_) => BED_NONE.to_string(), Err(e) => e.0.clone() }.into());
        let items = r.unwrap_or_default();
        u.set_bed_installed(m(items.iter().map(|i| {
            let kind = s(&i["kind"]);
            let mut sub = match kind.as_str() { "behavior" => "Behavior pack", "resource" => "Resource pack", "skin" => "Skin pack", "template" => "World template", _ => "World" }.to_string();
            let (version, project, title) = (s(&i["version"]), s(&i["project"]), s(&i["title"]));
            if !version.is_empty() { sub += &format!(", {version}"); }
            if !project.is_empty() && project != title { sub += &format!(", from {project}"); }
            BedrockItem { title: title.into(), sub: sub.into(), icon: Image::default(), world: kind == "world", busy: false }
        }).collect()));
        let urls: Vec<(usize, String)> = items.iter().enumerate().map(|(n, i)| (n, s(&i["icon"]))).filter(|(_, u)| !u.is_empty()).collect();
        st(|s| s.bed_items = items);
        thread(u, move || urls.into_iter().filter_map(|(n, url)| data::picture(&url, 88).map(|p| (n, p))).collect::<Vec<_>>(), move |u, pics| {
            if st(|s| s.bed_request) != req { return; }
            let model = u.get_bed_installed();
            for (n, px) in pics { if let Some(mut r) = model.row_data(n) { r.icon = Image::from_rgba8(px); model.set_row_data(n, r); } }
        });
    });
}

fn bed_backup(u: &AppWindow, n: usize) {
    let Some(i) = st(|s| s.bed_items.get(n).cloned()) else { return };
    let req = st(|s| s.bed_request);
    let busy = move |u: &AppWindow, on: bool| {
        let model = u.get_bed_installed();
        if st(|s| s.bed_request) == req { if let Some(mut r) = model.row_data(n) { r.busy = on; model.set_row_data(n, r); } }
    };
    busy(u, true);
    spawn(u, bedrock::bedrock_backup(s(&i["folder"])), move |u, r| {
        busy(u, false);
        match r { Ok(f) => { toast(u, &format!("Saved {f}"), 1); bed_folder(u, "backups"); } Err(e) => toast(u, &e.0, 2) }
    });
}

fn bed_remove(u: &AppWindow, n: usize) {
    let Some(i) = st(|s| s.bed_items.get(n).cloned()) else { return };
    let title = s(&i["title"]);
    ask(u, &format!("Remove \"{title}\" from Minecraft? It goes to the Recycle Bin, so you can still get it back."), "Remove", move |u| {
        spawn(u, bedrock::bedrock_remove(s(&i["kind"]), s(&i["folder"])), move |u, r| {
            match r { Ok(()) => toast(u, &format!("Removed {title}"), 1), Err(e) => toast(u, &e.0, 2) }
            bed_load_installed(u);
        });
    });
}

// ---------- accounts ----------

fn reload_accounts(u: &AppWindow) {
    let list: Vec<Value> = auth::list_accounts().into_iter().map(js).collect();
    let heads = st(|s| { s.accounts = list.clone(); s.heads.clone() });
    let rows: Vec<AccountRow> = list.iter().map(|a| {
        let (face, hat) = heads.get(&s(&a["uuid"])).cloned().unwrap_or_default();
        AccountRow { name: s(&a["name"]).into(), active: a["active"].as_bool().unwrap_or(false), face, hat }
    }).collect();
    u.set_accounts(m(rows));
    let acc = u.global::<Account>();
    match list.iter().find(|a| a["active"] == true).or(list.first()) {
        Some(a) => {
            acc.set_name(s(&a["name"]).into());
            acc.set_status("Signed in".into());
            let (face, hat) = heads.get(&s(&a["uuid"])).cloned().unwrap_or_default();
            acc.set_face(face);
            acc.set_hat(hat);
        }
        None => { acc.set_name("Sign in".into()); acc.set_status("No account".into()); acc.set_face(Image::default()); acc.set_hat(Image::default()); }
    }
    set_title(u);
    for a in list.iter().filter(|a| !heads.contains_key(&s(&a["uuid"]))) {
        let (uuid, skin) = (s(&a["uuid"]), s(&a["skin"]));
        thread(u, move || data::head(&uuid, &skin).map(|h| (uuid, h)), |u, r| {
            if let Some((uuid, (face, hat))) = r {
                st(|s| s.heads.insert(uuid, (Image::from_rgba8(face), Image::from_rgba8(hat))));
                reload_accounts(u);
            }
        });
    }
}

fn sign_in(u: &AppWindow) {
    spawn(u, auth::login_start(), |u, r| {
        let code = match r { Ok(c) => js(c), Err(e) => return toast(u, &e.0, 2) };
        let url = s(&code["verification_uri"]);
        st(|s| s.login_url = url.clone());
        u.set_signin_code(s(&code["user_code"]).into());
        u.set_signin_copied("".into());
        u.set_signin_open(true);
        open(&url);
        let (dc, interval, expires) = (s(&code["device_code"]), code["interval"].as_u64().unwrap_or(5), code["expires_in"].as_u64().unwrap_or(900));
        spawn(u, auth::login_finish(dc, interval, expires), |u, r| {
            u.set_signin_open(false);
            match r {
                Ok(a) => { toast(u, &format!("Signed in as {}", s(&js(a)["name"])), 1); reload_accounts(u); }
                Err(e) => { if !e.0.to_lowercase().contains("cancel") { toast(u, &e.0, 2); } }
            }
        });
    });
}

fn copy_text(text: &str) {
    use std::io::Write;
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        if let Ok(mut c) = std::process::Command::new("clip").stdin(std::process::Stdio::piped()).creation_flags(0x0800_0000).spawn() {
            // UTF-16 with a byte order mark, so clip keeps accents and symbols
            let mut b = vec![0xFF, 0xFE];
            for w in text.encode_utf16() { b.extend_from_slice(&w.to_le_bytes()); }
            if let Some(mut i) = c.stdin.take() { let _ = i.write_all(&b); }
            let _ = c.wait();
        }
    }
}

// ---------- settings, storage, updates, phone ----------

/// Dark or light, Christmas on or off: the colours, the sky, the snow and the trees (applyTheme() in state.js).
fn apply_theme(u: &AppWindow, light: bool, xmas: bool) {
    use std::sync::atomic::Ordering::Relaxed;
    background::XMAS.store(xmas, Relaxed);
    background::DAY.store(light, Relaxed);
    // with the sky drawn on the worker thread, show_theme runs when its pictures in this theme arrive
    if !background::WORKER.load(Relaxed) { show_theme(u, light, xmas); }
}

/// Switches the window's colours at once (no fades through the old ones), in the frame the matching sky is shown.
pub fn show_theme(u: &AppWindow, light: bool, xmas: bool) {
    let th = u.global::<Theme>();
    if th.get_light() == light && th.get_xmas() == xmas { return; }
    th.set_snap(true);
    th.set_xmas(xmas);
    th.set_light(light);
    set_title(u);
    let w = u.as_weak();
    slint::Timer::single_shot(std::time::Duration::from_millis(80), move || {
        if let Some(u) = w.upgrade() { u.global::<Theme>().set_snap(false); }
    });
}

/// VESPER_TEST=light|lightxmas: shows a theme without saving it, for checking.
pub fn test_theme(u: &AppWindow, light: bool, xmas: bool) {
    u.set_set_dark(!light);
    u.set_set_christmas(xmas);
    apply_theme(u, light, xmas);
}

/// The greeting in Home's hero, a letter at a time so it can carry the title's gradient (the software renderer
/// draws text in one colour).
fn set_title(u: &AppWindow) {
    let name = u.global::<Account>().get_name();
    let text = if name == "Sign in" { "Welcome to Vesper".to_string() } else { format!("{}, {name}", u.get_greeting()) };
    let th = u.global::<Theme>();
    let stops: [(f32, u32); 3] = match (th.get_light(), th.get_xmas()) {
        (false, true) => [(0.0, 0xffffff), (0.55, 0xffb3b3), (1.0, 0x7be0a0)],
        (false, false) => [(0.0, 0xffffff), (0.6, 0xc9bfff), (1.0, 0x8f7cff)],
        (true, true) => [(0.0, 0x8e1b22), (0.5, 0x5e5237), (1.0, 0x1f8a4c)],
        (true, false) => [(0.0, 0x0e2747), (0.5, 0x17468f), (1.0, 0x1f64d6)],
    };
    let at = |t: f32| -> Color {
        let i = if t <= stops[1].0 { 0 } else { 1 };
        let (a, b) = (stops[i], stops[i + 1]);
        let f = ((t - a.0) / (b.0 - a.0)).clamp(0.0, 1.0);
        let ch = |sh: u32| { let (x, y) = (((a.1 >> sh) & 255) as f32, ((b.1 >> sh) & 255) as f32); (x + (y - x) * f).round() as u8 };
        Color::from_rgb_u8(ch(16), ch(8), ch(0))
    };
    let chars: Vec<char> = text.chars().collect();
    let n = chars.len().max(2) as f32 - 1.0;
    u.set_title_runs(m(chars.iter().enumerate().map(|(i, c)| TitleRun { t: (if *c == ' ' { '\u{a0}' } else { *c }).to_string().into(), c: at(i as f32 / n) }).collect()));
}

fn load_settings(u: &AppWindow) {
    let s = settings::load();
    apply_theme(u, s.theme == "light", s.christmas);
    u.set_set_dark(s.theme != "light");
    u.set_set_christmas(s.christmas);
    u.set_set_ram(s.default_ram_mb as f32);
    u.set_set_java(s.java_path.into());
    u.set_set_presence(s.discord_presence);
    u.set_set_auto_update(s.auto_update);
    u.set_set_presence_available(presence::available());
}

fn save_settings(u: &AppWindow) {
    apply_theme(u, !u.get_set_dark(), u.get_set_christmas());
    let s = settings::Settings {
        theme: if u.get_set_dark() { "dark" } else { "light" }.into(),
        christmas: u.get_set_christmas(),
        default_ram_mb: u.get_set_ram().round() as u32,
        java_path: u.get_set_java().trim().to_string(),
        auto_update: u.get_set_auto_update(),
        discord_presence: u.get_set_presence(),
    };
    if let Err(e) = settings::save_settings(s) { toast(u, &e.0, 2); }
}

fn reload_storage(u: &AppWindow) {
    spawn(u, storage::storage_list(), |u, r| {
        let v = match r { Ok(v) => v, Err(e) => return toast(u, &e.0, 2) };
        let mut keys = vec![];
        let mut rows = vec![];
        for x in v["versions"].as_array().into_iter().flatten() {
            let used: Vec<String> = x["used_by"].as_array().into_iter().flatten().map(s).collect();
            keys.push((true, s(&x["id"])));
            rows.push(StorageRow {
                title: s(&x["id"]).into(),
                sub: format!("{}{}", data::bytes(x["size"].as_u64().unwrap_or(0)), if used.is_empty() { " · not used by any instance".into() } else { format!(" · used by {}", used.join(", ")) }).into(),
                deletable: used.is_empty(),
                header: false,
            });
        }
        if rows.is_empty() { keys.push((true, String::new())); rows.push(StorageRow { title: "".into(), sub: "None downloaded yet.".into(), deletable: false, header: false }); }
        if v["rust_builds"].as_array().is_some_and(|a| !a.is_empty()) {
            keys.push((true, String::new()));
            rows.push(StorageRow { title: "Rust edition".into(), sub: "".into(), deletable: false, header: true });
        }
        for b in v["rust_builds"].as_array().into_iter().flatten() {
            let current = b["current"].as_bool().unwrap_or(false);
            keys.push((false, s(&b["id"])));
            rows.push(StorageRow {
                title: format!("Rust edition {}", s(&b["id"])).into(),
                sub: format!("{} · {}", data::bytes(b["size"].as_u64().unwrap_or(0)), if current { "the one Play uses" } else { "an earlier build" }).into(),
                deletable: !current,
                header: false,
            });
        }
        st(|s| s.storage = keys);
        u.set_storage(m(rows));
    });
}

fn delete_storage(u: &AppWindow, n: usize) {
    let Some((ver, id)) = st(|s| s.storage.get(n).cloned()) else { return };
    let q = if ver { format!("Delete Minecraft {id}? Play downloads it again if an instance needs it.") } else { format!("Delete the Rust edition's build {id} and its prepared files?") };
    ask(u, &q, "Delete", move |u| {
        let r = if ver { storage::delete_version(id.clone(), games()) } else { storage::delete_rust_build(id.clone(), games()) };
        match r { Ok(()) => toast(u, &if ver { format!("Deleted {id}") } else { "Build deleted".into() }, 1), Err(e) => toast(u, &e.0, 2) }
        reload_storage(u);
    });
}

/// "1.10.0" > "1.9.2"
fn newer(a: &str, b: &str) -> bool {
    let p = |v: &str| v.trim_start_matches('v').split('.').map(|x| x.parse::<u64>().unwrap_or(0)).collect::<Vec<_>>();
    p(a) > p(b)
}

/// `quiet`: the check when Vesper starts, which says nothing unless there is an update.
fn check_updates(u: &AppWindow, quiet: bool) {
    spawn(u, updater::latest(), move |u, r| match r {
        Ok(v) if newer(&s(&v["version"]), env!("CARGO_PKG_VERSION_LAUNCHER")) => {
            let (ver, cur) = (s(&v["version"]), env!("CARGO_PKG_VERSION_LAUNCHER"));
            match updater::entry(&v) {
                // this release has this app's exe: update in place (promptUpdate in shell.js)
                Some((url, sig)) => ask(u, &format!("Vesper {ver} is available. You are on version {cur}. Vesper downloads it, then restarts."), "Update now", move |u| install_update(u, ver, url, sig)),
                None => ask(u, &format!("Vesper {ver} is available. You are on version {cur}."), "Download", |_| open("https://playvesper.xyz")),
            }
        }
        Ok(_) => if !quiet { toast(u, "Vesper is up to date", 1) },
        Err(e) => if !quiet { toast(u, &format!("Could not check for updates: {e}"), 2) },
    });
}

/// Downloads the new version with the progress dock showing, then starts it and closes this one.
fn install_update(u: &AppWindow, ver: String, url: String, sig: String) {
    let label = format!("Downloading Vesper {ver}");
    toast(u, &format!("{label}..."), 1);
    spawn(u, async move {
        use tauri::Emitter;
        updater::install(&url, &sig, |done, total| { let _ = app().emit("progress", json!({ "label": label, "done": done, "total": total })); }).await
    }, |u, r| match r {
        Ok(exe) => {
            match std::process::Command::new(&exe).spawn() {
                Ok(_) => { let _ = slint::quit_event_loop(); }
                Err(e) => toast(u, &format!("Updated. Start Vesper again to use the new version ({e})."), 1),
            }
        }
        Err(e) => { u.set_progress_total(0.0); toast(u, &e, 2); }
    });
}

fn mb(n: u64) -> String { format!("{:.0} MB", n as f64 / 1_048_576.0) }

fn send_to_phone(u: &AppWindow) {
    spawn(u, phone::phone_share_start(app().clone()), |u, r| {
        let info = match r { Ok(v) => v, Err(e) => return toast(u, &e.0, 2) };
        u.set_phone_intro(format!("On your phone, open Vesper, switch to Java and tap Get from computer. Pick {} and enter this code:", s(&info["name"])).into());
        u.set_phone_code(s(&info["code"]).into());
        u.set_phone_address(s(&info["address"]).into());
        u.set_phone_state(format!("Waiting for your phone… ({} files, {})", info["files"].as_u64().unwrap_or(0), mb(info["bytes"].as_u64().unwrap_or(0))).into());
        u.set_phone_progress(-1.0);
        u.set_phone_open(true);
    });
}

fn phone_event(u: &AppWindow, p: &Value) {
    if !u.get_phone_open() { return; }
    let (sent, total) = (p["sent"].as_u64().unwrap_or(0), p["total"].as_u64().unwrap_or(1).max(1));
    match p["state"].as_str().unwrap_or("") {
        "connected" => u.set_phone_state("Phone connected. Starting…".into()),
        st @ ("sending" | "sent") => {
            u.set_phone_progress(sent as f32 / total as f32);
            u.set_phone_state(if st == "sent" { "Sent. Your phone is checking the files.".into() } else { format!("Sending… {} of {}", mb(sent), mb(total)) }.into());
        }
        "done" => { toast(u, "Your phone has the files. Java Edition is ready there.", 1); phone::phone_share_stop(); u.set_phone_open(false); }
        "wrong-code" => u.set_phone_state(format!("The phone entered a wrong code ({} tries left).", p["tries_left"].as_u64().unwrap_or(0)).into()),
        "closed" => u.set_phone_state(s(&p["reason"]).into()),
        "error" => u.set_phone_state(format!("The transfer stopped: {}", s(&p["message"])).into()),
        _ => {}
    }
}

// ---------- In-game HUD (the same file and rules as hud-schema.js) ----------

struct El { id: &'static str, name: &'static str, tpl: &'static str, sample: &'static str, x: f64, y: f64, on: bool, addon: bool }
const ELEMENTS: [El; 12] = [
    El { id: "fps", name: "FPS", tpl: "FPS: {v}", sample: "144", x: 0.01, y: 0.02, on: true, addon: false },
    El { id: "cps", name: "CPS", tpl: "CPS: {v}", sample: "8 | 5", x: 0.01, y: 0.1, on: true, addon: false },
    El { id: "frametime", name: "Frame time", tpl: "Frame: {v}", sample: "6.9 ms", x: 0.01, y: 0.5, on: false, addon: false },
    El { id: "memory", name: "Memory", tpl: "RAM: {v}", sample: "1.4 / 4.0 GB", x: 0.01, y: 0.42, on: false, addon: false },
    El { id: "clock", name: "Clock", tpl: "{v}", sample: "21:45", x: 0.5, y: 0.01, on: false, addon: false },
    El { id: "session", name: "Playtime", tpl: "Playtime: {v}", sample: "42:10", x: 0.01, y: 0.58, on: false, addon: false },
    El { id: "keystrokes", name: "Keystrokes", tpl: "", sample: "", x: 0.01, y: 0.72, on: true, addon: false },
    El { id: "ping", name: "Ping", tpl: "Ping: {v}", sample: "32 ms", x: 0.01, y: 0.18, on: true, addon: true },
    El { id: "coords", name: "Coordinates", tpl: "XYZ: {v}", sample: "120 / 64 / -340", x: 0.01, y: 0.26, on: true, addon: true },
    El { id: "direction", name: "Direction", tpl: "Facing: {v}", sample: "North", x: 0.01, y: 0.34, on: false, addon: true },
    El { id: "armor", name: "Armor status", tpl: "", sample: "", x: 0.96, y: 0.74, on: true, addon: true },
    El { id: "potions", name: "Potion effects", tpl: "", sample: "", x: 0.99, y: 0.02, on: false, addon: true },
];

fn look() -> Value {
    json!({ "scale": 1, "labelColor": "#c9bfff", "valueColor": "#ffffff", "rainbow": false, "shadow": true, "bg": "#0b0b17", "bgOpacity": 0.55, "border": "#8f7cff", "borderOpacity": 0.35, "borderWidth": 1, "radius": 4, "padding": 4 })
}

fn preset(name: &str) -> Value {
    let mut p = look();
    let extra = match name {
        "Vesper Night" => json!({ "radius": 5 }),
        "Vesper Day" => json!({ "labelColor": "#1f64d6", "valueColor": "#14213d", "shadow": false, "bg": "#ffffff", "bgOpacity": 0.62, "border": "#1f64d6", "borderOpacity": 0.35, "radius": 5 }),
        "Glass" => json!({ "labelColor": "#e8eeff", "bg": "#ffffff", "bgOpacity": 0.12, "border": "#ffffff", "borderOpacity": 0.4, "radius": 7 }),
        "Transparent" => json!({ "labelColor": "#ffffff", "bgOpacity": 0, "borderOpacity": 0, "radius": 0, "padding": 2 }),
        "Neon" => json!({ "labelColor": "#3dfcff", "valueColor": "#ff7af5", "bg": "#05020f", "bgOpacity": 0.65, "border": "#ff3df2", "borderOpacity": 0.9, "radius": 3 }),
        _ => json!({}),
    };
    for (k, v) in extra.as_object().unwrap() { p[k] = v.clone(); }
    p
}

fn default_hud() -> Value {
    let mut els = serde_json::Map::new();
    for e in &ELEMENTS {
        let mut v = json!({ "enabled": e.on, "x": e.x, "y": e.y, "template": e.tpl });
        for (k, x) in look().as_object().unwrap() { v[k] = x.clone(); }
        els.insert(e.id.into(), v);
    }
    json!({ "version": 1, "enabled": true, "scale": 1, "elements": els })
}

/// Fill in anything missing or out of range, so old or hand-edited files never break the editor (mergeHud).
fn merge_hud(saved: &Value) -> Value {
    let mut d = default_hud();
    if !saved.is_object() { return d; }
    let num = |v: &Value, lo: f64, hi: f64, def: &Value| -> Value { v.as_f64().map(|x| json!(x.clamp(lo, hi))).unwrap_or_else(|| def.clone()) };
    let hex = |v: &Value, def: &Value| -> Value {
        match v.as_str() { Some(h) if h.len() == 7 && h.starts_with('#') && h[1..].chars().all(|c| c.is_ascii_hexdigit()) => json!(h.to_lowercase()), _ => def.clone() }
    };
    d["enabled"] = json!(saved["enabled"] != false);
    d["scale"] = num(&saved["scale"], 0.5, 3.0, &json!(1));
    for e in &ELEMENTS {
        let sv = &saved["elements"][e.id];
        let t = &mut d["elements"][e.id];
        if let Some(b) = sv["enabled"].as_bool() { t["enabled"] = json!(b); }
        t["x"] = num(&sv["x"], 0.0, 1.0, &t["x"]);
        t["y"] = num(&sv["y"], 0.0, 1.0, &t["y"]);
        if let Some(tp) = sv["template"].as_str().filter(|tp| tp.chars().count() <= 60) { t["template"] = json!(tp); }
        t["scale"] = num(&sv["scale"], 0.5, 3.0, &t["scale"]);
        for k in ["labelColor", "valueColor", "bg", "border"] { t[k] = hex(&sv[k], &t[k]); }
        for k in ["bgOpacity", "borderOpacity"] { t[k] = num(&sv[k], 0.0, 1.0, &t[k]); }
        t["borderWidth"] = num(&sv["borderWidth"], 0.0, 4.0, &t["borderWidth"]);
        t["radius"] = num(&sv["radius"], 0.0, 12.0, &t["radius"]);
        t["padding"] = num(&sv["padding"], 0.0, 12.0, &t["padding"]);
        t["rainbow"] = json!(sv["rainbow"] == true);
        t["shadow"] = json!(sv["shadow"] != false);
    }
    d
}

fn color(v: &Value) -> Color {
    let n = u32::from_str_radix(v.as_str().unwrap_or("#000000").trim_start_matches('#'), 16).unwrap_or(0);
    Color::from_rgb_u8((n >> 16) as u8, (n >> 8) as u8, n as u8)
}

fn hud_rows(h: &Value) -> Vec<HudEl> {
    ELEMENTS.iter().map(|e| {
        let c = &h["elements"][e.id];
        let f = |k: &str| c[k].as_f64().unwrap_or(0.0) as f32;
        let tpl = c["template"].as_str().unwrap_or(e.tpl);
        let (pre, post, has) = match tpl.split_once("{v}") { Some((a, b)) => (a, b, true), None => (tpl, "", false) };
        HudEl {
            id: e.id.into(),
            pre: pre.into(),
            post: post.into(),
            has_value: has,
            shadow: c["shadow"] != false,
            rainbow: c["rainbow"] == true,
            special: matches!(e.id, "keystrokes" | "armor" | "potions"),
            name: e.name.into(),
            on: c["enabled"].as_bool().unwrap_or(e.on),
            sample: e.sample.into(),
            x: f("x"),
            y: f("y"),
            addon: e.addon,
            scale: f("scale"),
            label: color(&c["labelColor"]),
            value: color(&c["valueColor"]),
            bg: color(&c["bg"]),
            bg_a: f("bgOpacity"),
            border: color(&c["border"]),
            border_a: f("borderOpacity"),
            border_w: f("borderWidth"),
            radius: f("radius"),
            pad: f("padding"),
        }
    }).collect()
}

fn show_hud(u: &AppWindow) {
    let rows = hud_rows(&st(|s| s.hud.clone()));
    let cur = u.get_hud();
    if cur.row_count() == rows.len() {
        for (n, r) in rows.into_iter().enumerate() { if cur.row_data(n).as_ref() != Some(&r) { cur.set_row_data(n, r); } }
    } else {
        u.set_hud(m(rows));
    }
}

/// Copy the selected element's style into the side panel.
fn hud_load_selected(u: &AppWindow) {
    let h = st(|s| s.hud.clone());
    let id = ELEMENTS[u.get_hud_selected().clamp(0, 11) as usize].id;
    let c = &h["elements"][id];
    u.set_hud_shown(h["enabled"] != false);
    u.set_hud_overall(h["scale"].as_f64().unwrap_or(1.0) as f32);
    u.set_hud_size(c["scale"].as_f64().unwrap_or(1.0) as f32);
    u.set_hud_bg_opacity(c["bgOpacity"].as_f64().unwrap_or(0.55) as f32);
    u.set_hud_corner(c["radius"].as_f64().unwrap_or(4.0) as f32);
    u.set_hud_rainbow(c["rainbow"] == true);
    u.set_hud_shadow(c["shadow"] != false);
    u.set_hud_template(c["template"].as_str().unwrap_or_default().into());
    u.set_hud_label_color(color(&c["labelColor"]));
    u.set_hud_value_color(color(&c["valueColor"]));
    u.set_hud_bg_color(color(&c["bg"]));
    u.set_hud_border_color(color(&c["border"]));
    u.set_hud_border_opacity(c["borderOpacity"].as_f64().unwrap_or(0.35) as f32);
    u.set_hud_border_width(c["borderWidth"].as_f64().unwrap_or(1.0) as f32);
    u.set_hud_padding(c["padding"].as_f64().unwrap_or(4.0) as f32);
}

fn hex(c: Color) -> String { format!("#{:02x}{:02x}{:02x}", c.red(), c.green(), c.blue()) }

/// Windows' colour picker, starting on `c`; None when cancelled (an <input type="color">).
fn pick_color(u: &AppWindow, c: Color) -> Option<Color> {
    #[repr(C)]
    struct Cc { size: u32, owner: isize, inst: isize, rgb: u32, custom: *mut u32, flags: u32, data: isize, hook: isize, template: *const u16 }
    #[link(name = "comdlg32")]
    extern "system" { fn ChooseColorW(p: *mut Cc) -> i32; }
    thread_local! { static CUSTOM: RefCell<[u32; 16]> = const { RefCell::new([0x00ffffff; 16]) }; }
    let mut owner = 0isize;
    {
        use slint::winit_030::winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};
        use slint::winit_030::WinitWindowAccessor;
        u.window().with_winit_window(|w| { if let Ok(h) = w.window_handle() { if let RawWindowHandle::Win32(h) = h.as_raw() { owner = h.hwnd.get(); } } });
    }
    CUSTOM.with(|cu| {
        let mut cu = cu.borrow_mut();
        let mut cc = Cc { size: std::mem::size_of::<Cc>() as u32, owner, inst: 0, rgb: c.red() as u32 | (c.green() as u32) << 8 | (c.blue() as u32) << 16,
            custom: cu.as_mut_ptr(), flags: 0x1 | 0x2, data: 0, hook: 0, template: std::ptr::null() }; // CC_RGBINIT | CC_FULLOPEN
        (unsafe { ChooseColorW(&mut cc) } != 0).then(|| Color::from_rgb_u8(cc.rgb as u8, (cc.rgb >> 8) as u8, (cc.rgb >> 16) as u8))
    })
}

/// The colour fields: label, value, background, border.
fn hud_color(u: &AppWindow, key: &str) {
    let cur = match key { "labelColor" => u.get_hud_label_color(), "valueColor" => u.get_hud_value_color(), "bg" => u.get_hud_bg_color(), _ => u.get_hud_border_color() };
    let Some(c) = pick_color(u, cur) else { return };
    match key { "labelColor" => u.set_hud_label_color(c), "valueColor" => u.set_hud_value_color(c), "bg" => u.set_hud_bg_color(c), _ => u.set_hud_border_color(c) }
    hud_changed(u);
}

/// The small buttons: Fully transparent, Solid, Use this style for all, Reset (the data-q handlers in hud.js).
fn hud_quick(u: &AppWindow, what: &str) {
    let id = ELEMENTS[u.get_hud_selected().clamp(0, 11) as usize].id;
    match what {
        "clear" => { u.set_hud_bg_opacity(0.0); u.set_hud_border_opacity(0.0); hud_changed(u); }
        "solid" => { u.set_hud_bg_opacity(1.0); hud_changed(u); }
        "all" => {
            st(|s| {
                let c = s.hud["elements"][id].clone();
                for e in &ELEMENTS { for k in look().as_object().unwrap().keys() { s.hud["elements"][e.id][k] = c[k].clone(); } }
            });
            show_hud(u);
            hud_save_soon(u);
            toast(u, "Style copied to every element", 1);
        }
        _ => {
            st(|s| {
                let on = s.hud["elements"][id]["enabled"].clone();
                s.hud["elements"][id] = default_hud()["elements"][id].clone();
                s.hud["elements"][id]["enabled"] = on;
            });
            hud_load_selected(u);
            show_hud(u);
            hud_save_soon(u);
        }
    }
}

fn hud_save_soon(u: &AppWindow) {
    u.set_hud_status("Saving...".into());
    let w = u.as_weak();
    st(|s| s.hud_timer.start(TimerMode::SingleShot, Duration::from_millis(300), move || {
        let Some(u) = w.upgrade() else { return };
        match hud::save_hud(st(|s| s.hud.clone())) { Ok(()) => u.set_hud_status("Saved".into()), Err(e) => toast(&u, &e.0, 2) }
    }));
}

fn hud_changed(u: &AppWindow) {
    let id = ELEMENTS[u.get_hud_selected().clamp(0, 11) as usize].id;
    let r2 = |v: f32| ((v as f64) * 100.0).round() / 100.0;
    st(|s| {
        s.hud["enabled"] = json!(u.get_hud_shown());
        s.hud["scale"] = json!(r2(u.get_hud_overall()));
        let c = &mut s.hud["elements"][id];
        c["scale"] = json!(r2(u.get_hud_size()));
        c["bgOpacity"] = json!(r2(u.get_hud_bg_opacity()));
        c["radius"] = json!(u.get_hud_corner().round());
        c["rainbow"] = json!(u.get_hud_rainbow());
        c["shadow"] = json!(u.get_hud_shadow());
        c["template"] = json!(u.get_hud_template().chars().take(60).collect::<String>());
        c["labelColor"] = json!(hex(u.get_hud_label_color()));
        c["valueColor"] = json!(hex(u.get_hud_value_color()));
        c["bg"] = json!(hex(u.get_hud_bg_color()));
        c["border"] = json!(hex(u.get_hud_border_color()));
        c["borderOpacity"] = json!(r2(u.get_hud_border_opacity()));
        c["borderWidth"] = json!(((u.get_hud_border_width() as f64) * 2.0).round() / 2.0);
        c["padding"] = json!(u.get_hud_padding().round());
    });
    show_hud(u);
    hud_save_soon(u);
}

// ---------- start ----------

pub fn init(ui: &AppWindow) {
    let weak = std::sync::Mutex::new(ui.as_weak());
    let handle = AppHandle::new(move |ev, v| {
        let ev = ev.to_string();
        let _ = weak.lock().unwrap().upgrade_in_event_loop(move |u| on_event(&u, &ev, v));
    });
    handle.manage(launch::Running::default());
    let _ = APP.set(handle);
    // backend code may start Tokio tasks from this thread too
    std::mem::forget(rt().enter());
    presence::start(settings::load().discord_presence);

    let ui_state: Value = std::fs::read(paths::root().join("native-ui.json")).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
    ui.set_side_collapsed(ui_state["sidebar"] == true);
    let favs: Vec<String> = std::fs::read(favs_file()).ok().and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
    st(|s| s.favs = favs.into_iter().collect());
    reload_instances(ui);
    reload_accounts(ui);
    load_settings(ui);
    reload_storage(ui);
    let h = merge_hud(&hud::get_hud());
    st(|s| s.hud = h);
    show_hud(ui);
    hud_load_selected(ui);

    // the greeting, What's new and Minecraft's news
    let hour = local_hour();
    ui.set_greeting(if hour < 5 { "Still up" } else if hour < 12 { "Good morning" } else if hour < 18 { "Good afternoon" } else { "Good evening" }.into());
    set_title(ui);
    let version = env!("CARGO_PKG_VERSION_LAUNCHER");
    ui.set_version(version.into());
    ui.set_changelog(m(data::changelog(include_str!("../../src/js/changelog.js")).into_iter().map(|r| LogEntry {
        here: r.version == version,
        date: data::long_date(&r.date).into(),
        version: r.version.into(),
        title: r.title.into(),
        items: m(r.items.into_iter().map(Into::into).collect()),
    }).collect()));
    thread(ui, || data::news().unwrap_or_default(), |u, list| {
        u.set_news(m(list.iter().map(|n| NewsItem { title: n.title.as_str().into(), version: n.version.as_str().into(), image: Image::default() }).collect()));
        u.set_news_loading(false);
        for (n, item) in list.into_iter().enumerate() {
            thread(u, move || data::picture(&item.image, 640), move |u, px| {
                if let Some(px) = px { let news = u.get_news(); if let Some(mut r) = news.row_data(n) { r.image = Image::from_rgba8(px); news.set_row_data(n, r); } }
            });
        }
    });

    // ---- callbacks ----
    macro_rules! on {
        ($set:ident, |$u:ident $(, $a:ident)*| $body:expr) => {{
            let w = ui.as_weak();
            ui.$set(move |$($a),*| { if let Some($u) = w.upgrade() { let $u = &$u; $body } });
        }};
    }
    on!(on_play, |u, i| play(u, i as usize));
    on!(on_instance_act, |u, i, a| instance_act(u, i as usize, &a));
    on!(on_goo, |u, n| match n {
        0 => open_form(u, None),
        1 => import_mrpack(u),
        _ => open_data_folder(),
    });
    on!(on_console_kill, |_u| if let Some(id) = st(|s| s.console_id.clone()) { launch::kill_game(games(), id); });
    on!(on_console_clear, |u| {
        if let Some(id) = st(|s| s.console_id.clone()) { st(|s| s.logs.insert(id, vec![])); }
        if let Some(m) = st(|s| s.console_model.clone()) { m.set_vec(vec![]); }
        let _ = u;
    });
    on!(on_console_copy, |u| {
        let text = st(|s| s.console_id.as_ref().and_then(|id| s.logs.get(id)).map(|l| l.iter().map(|x| x.text.to_string()).collect::<Vec<_>>().join("\n"))).unwrap_or_default();
        copy_text(&text);
        u.set_console_copy_label("Copied".into());
        let w = u.as_weak();
        Timer::single_shot(Duration::from_millis(1400), move || { if let Some(u) = w.upgrade() { u.set_console_copy_label("Copy".into()); } });
    });
    on!(on_side_changed, |_u, on| { let _ = std::fs::write(paths::root().join("native-ui.json"), serde_json::to_vec(&json!({ "sidebar": on })).unwrap_or_default()); });
    on!(on_ask_answer, |u, yes| {
        u.set_ask_open(false);
        if let Some(f) = st(|s| s.ask.take()) { if yes { f(u); } }
    });
    on!(on_form_changed, |u, what| {
        if what.as_str() == "type" { fill_versions(u); }
        fill_loader(u);
    });
    on!(on_form_save, |u| form_save(u));
    on!(on_form_open_store, |u| bed_act(u, "store"));
    on!(on_form_cancel, |u| u.set_form_open(false));

    on!(on_mod_search, |u| search_soon(u));
    on!(on_mod_load_more, |u| mod_search(u, false));
    on!(on_mod_install, |u, i| mod_install(u, i as usize));
    on!(on_proj_open_hit, |u, i| open_project(u, i as usize));
    on!(on_proj_install, |u| project_install(u, None));
    on!(on_proj_install_version, |u, i| project_install(u, Some(i as usize)));
    on!(on_proj_open_page, |u| { let p = st(|s| s.proj_page.clone()); if !p.is_empty() { open(&p); } });
    on!(on_proj_toggled, |u| {
        let Some(n) = st(|s| s.proj.as_ref().map(|p| p.5)) else { return };
        native_toggle(u, n);
        u.set_proj_on(u.get_mod_hits().row_data(n).map(|r| r.on).unwrap_or(false));
    });
    on!(on_mod_toggle, |u, i| installed_act(u, i as usize, false));
    on!(on_mod_remove, |u, i| installed_act(u, i as usize, true));
    on!(on_mod_update_all, |u| update_all(u));
    on!(on_mod_native, |u, i| native_toggle(u, i as usize));
    on!(on_mod_update_game, |u| update_game(u));
    on!(on_mod_open_folder, |u| { if let Some(i) = mod_inst(u) { let _ = instances::open_instance_folder(app().clone(), i.id); } });

    on!(on_bed_act, |u, a| bed_act(u, &a));
    on!(on_bed_install, |u, i| bed_install(u, i as usize));
    on!(on_bed_open, |u, i| bed_open(u, i as usize));
    on!(on_bed_backup, |u, i| bed_backup(u, i as usize));
    on!(on_bed_remove, |u, i| bed_remove(u, i as usize));

    on!(on_account_add, |u| sign_in(u));
    on!(on_account_use, |u, i| {
        if let Some(a) = st(|s| s.accounts.get(i as usize).cloned()) {
            if let Err(e) = auth::set_active_account(s(&a["uuid"])) { toast(u, &e.0, 2); }
            reload_accounts(u);
        }
    });
    on!(on_account_remove, |u, i| {
        if let Some(a) = st(|s| s.accounts.get(i as usize).cloned()) {
            ask(u, "Remove this account from Vesper? You can sign in again later.", "Remove", move |u| {
                if let Err(e) = auth::remove_account(s(&a["uuid"])) { toast(u, &e.0, 2); }
                reload_accounts(u);
            });
        }
    });
    on!(on_signin_link, |_u| open(&st(|s| s.login_url.clone())));
    on!(on_signin_copy, |u| {
        copy_text(&u.get_signin_code());
        u.set_signin_copied("Copied".into());
        let w = u.as_weak();
        st(|s| s.copied_timer.start(TimerMode::SingleShot, Duration::from_millis(1500), move || { if let Some(u) = w.upgrade() { u.set_signin_copied("".into()); } }));
    });
    on!(on_signin_cancel, |u| { auth::login_cancel(); u.set_signin_open(false); });

    on!(on_settings_save, |u| save_settings(u));
    on!(on_open_data, |_u| open_data_folder());
    on!(on_check_updates, |u| check_updates(u, false));
    on!(on_page_changed, |_u, p| presence::set_page(["home", "instances", "mods", "hud", "accounts", "settings"][p.clamp(0, 5) as usize]));
    on!(on_delete_storage, |u, i| delete_storage(u, i as usize));
    on!(on_send_to_phone, |u| send_to_phone(u));
    on!(on_phone_stop, |u| { phone::phone_share_stop(); u.set_phone_open(false); });

    on!(on_hud_changed, |u| hud_changed(u));
    on!(on_hud_picked, |u, _i| hud_load_selected(u));
    on!(on_hud_color, |u, key| hud_color(u, &key));
    on!(on_hud_quick, |u, what| hud_quick(u, &what));
    on!(on_hud_move, |u, i, x, y| {
        let snap = |v: f32| if (v - 0.5).abs() < 0.015 { 0.5 } else { (v as f64 * 10000.0).round() / 10000.0 };
        let id = ELEMENTS[(i as usize).min(11)].id;
        st(|s| { s.hud["elements"][id]["x"] = json!(snap(x)); s.hud["elements"][id]["y"] = json!(snap(y)); });
        show_hud(u);
        hud_save_soon(u);
    });
    on!(on_hud_toggle, |u, i, on| {
        let id = ELEMENTS[(i as usize).min(11)].id;
        st(|s| s.hud["elements"][id]["enabled"] = json!(on));
        show_hud(u);
        hud_save_soon(u);
    });
    on!(on_hud_preset, |u, name| {
        let p = preset(&name);
        st(|s| for e in &ELEMENTS { for (k, v) in p.as_object().unwrap() { s.hud["elements"][e.id][k] = v.clone(); } });
        show_hud(u);
        hud_load_selected(u);
        hud_save_soon(u);
    });
    on!(on_hud_reset, |u| {
        st(|s| s.hud = default_hud());
        u.set_hud_selected(0);
        show_hud(u);
        hud_load_selected(u);
        hud_save_soon(u);
    });

    on!(on_community, |_u| open("https://discord.gg/FpHGhHCwgU"));
    on!(on_open_news, |_u| open("https://www.minecraft.net/en-us/updates"));

    // refresh the sign-in and fetch the real skin, then redraw the account (boot() in main.js)
    // the old picture stays until the new one is ready, so it never blinks
    spawn(ui, auth::refresh_profile(), |u, r| {
        if r.is_err() { return; }
        reload_accounts(u);
        for a in st(|s| s.accounts.clone()) {
            let (uuid, skin) = (s(&a["uuid"]), s(&a["skin"]));
            thread(u, move || data::head(&uuid, &skin).map(|h| (uuid, h)), |u, r| {
                if let Some((uuid, (face, hat))) = r { st(|s| s.heads.insert(uuid, (Image::from_rgba8(face), Image::from_rgba8(hat)))); reload_accounts(u); }
            });
        }
    });
    if settings::load().auto_update { check_updates(ui, true); }
    presence::set_page("home");
    // the Mod Library's first list, once the window is up
    st(|s| s.kind = (-1, -1, -1));
    let w = ui.as_weak();
    slint::Timer::single_shot(Duration::from_millis(50), move || { if let Some(u) = w.upgrade() { mod_search(&u, true); } });
}

/// The hour of the day on this computer's clock.
fn local_hour() -> u64 {
    #[repr(C)]
    struct St { y: u16, mo: u16, dw: u16, d: u16, h: u16, mi: u16, s: u16, ms: u16 }
    extern "system" { fn GetLocalTime(t: *mut St); }
    let mut t = St { y: 0, mo: 0, dw: 0, d: 0, h: 0, mi: 0, s: 0, ms: 0 };
    unsafe { GetLocalTime(&mut t) };
    t.h as u64
}

/// VESPER_DUMP=dir: writes what the web pages read (instances, settings, news, mods...) as JSON, for side-by-side checks.
pub fn dump(dir: &str) {
    let d = std::path::Path::new(dir);
    let _ = std::fs::create_dir_all(d);
    let put = |name: &str, v: Value| { let _ = std::fs::write(d.join(format!("{name}.json")), serde_json::to_string(&v).unwrap_or_default()); };
    put("list_instances", js(instances::list().unwrap_or_default()));
    put("list_accounts", js(auth::list_accounts()));
    put("get_settings", js(settings::load()));
    put("get_hud", hud::get_hud());
    rt().block_on(async {
        put("get_news", js(mojang::get_news().await.ok()));
        put("modrinth_categories", js(modrinth::modrinth_categories().await.ok()));
        put("modrinth_search", js(modrinth::modrinth_search(String::new(), "mod".into(), vec![], None, None, "relevance".into(), 0).await.ok()));
        put("storage_list", js(storage::storage_list().await.ok()));
    });
}

/// VESPER_TEST=console: the game log with sample lines, without starting a game.
pub fn test_console(u: &AppWindow) {
    let Some(id) = st(|s| s.insts.first().map(|i| i.id.clone())) else { return };
    u.set_page(1);
    open_console(u, &id);
    for (l, e) in [("[12:00:01] [main/INFO]: Loading Minecraft 26.3", false), ("[12:00:02] [main/WARN]: Missing sound for event", false),
        ("[12:00:03] [Render thread/ERROR]: Sample error line", false), ("Game closed (exit code 0)", false)] { append_log(u, &id, l, e); }
}

/// VESPER_TEST=rust: the Mod Library with the first Rust instance chosen.
pub fn test_rust_library(u: &AppWindow) {
    let Some(n) = st(|s| s.insts.iter().position(|i| i.loader == "rust")) else { return };
    u.set_page(2);
    u.set_mod_target(n as i32);
    mod_search(u, true);
}

/// VESPER_TEST=bedrock...: the Mod Library with a Bedrock instance chosen (one made up for the test, never saved).
pub fn test_bedrock(u: &AppWindow, tab: i32) {
    let v = serde_json::json!({ "id": "bedrock-test", "name": "Bedrock", "mc_version": bedrock::version().unwrap_or_default(), "loader": "bedrock" });
    let n = st(|s| s.insts.iter().position(|i| i.loader == "bedrock").unwrap_or_else(|| { s.insts.push(serde_json::from_value(v).unwrap()); s.insts.len() - 1 }));
    show_instances(u);
    u.set_page(2);
    u.set_mod_target(n as i32);
    u.set_bed_tab(tab);
    mod_search(u, true);
}

/// VESPER_TEST=project|horizonproject: searches the Mod Library (Modrinth, or a Rust instance's Horizon library) and
/// opens the first result's details window (reads only).
pub fn test_project(u: &AppWindow, horizon: bool) {
    if horizon { test_rust_library(u); } else { u.set_page(2); u.set_mod_tab(0); u.set_mod_source(0); mod_search(u, true); }
    let w = u.as_weak();
    Timer::single_shot(Duration::from_millis(5000), move || { if let Some(u) = w.upgrade() { open_project(&u, 0); } });
}

pub fn test_toast(u: &AppWindow) { toast(u, "Installed Sodium and 1 required dependency", 1); }
