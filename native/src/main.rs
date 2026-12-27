#![cfg_attr(all(not(debug_assertions), not(feature = "console")), windows_subsystem = "windows")]
//! Vesper's interface in Slint, with no web view: the window, the menu and every page, drawn over the same animated
//! sky as the web version (a starry night, or a sunny day in Light). Its buttons use the launcher's own backend.

mod app;
mod background;
mod data;
mod updater;
// The launcher's backend, the same files the current app builds (see shim/ for the Tauri stand-in).
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/auth.rs"]
mod auth;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/bedrock.rs"]
mod bedrock;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/curseforge.rs"]
mod curseforge;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/download.rs"]
mod download;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/error.rs"]
mod error;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/horizon_mods.rs"]
mod horizon_mods;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/hud.rs"]
mod hud;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/hud_rust.rs"]
mod hud_rust;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/instances.rs"]
mod instances;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/launch.rs"]
mod launch;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/loaders.rs"]
mod loaders;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/modrinth.rs"]
mod modrinth;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/mojang.rs"]
mod mojang;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/mrpack.rs"]
mod mrpack;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/optimize.rs"]
mod optimize;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/paths.rs"]
mod paths;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/perf.rs"]
mod perf;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/phone.rs"]
mod phone;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/presence.rs"]
mod presence;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/rust.rs"]
mod rust;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/settings.rs"]
mod settings;
#[allow(dead_code, unused_imports)]
#[path = "../../src-tauri/src/storage.rs"]
mod storage;

use slint::winit_030::WinitWindowAccessor;
use slint::{ComponentHandle, Image, Model, ModelRc, Rgba8Pixel, SharedPixelBuffer, VecModel};
use std::cell::RefCell;
use std::rc::Rc;
use std::time::Instant;

/// Windows 11 gives a window without a title bar square corners and no shadow; ask for the normal ones back.
#[cfg(windows)]
fn round_corners(ui: &AppWindow) {
    use slint::winit_030::winit::platform::windows::WindowExtWindows;
    use slint::winit_030::winit::raw_window_handle::{HasWindowHandle, RawWindowHandle};
    #[link(name = "dwmapi")]
    extern "system" { fn DwmSetWindowAttribute(hwnd: isize, attr: u32, value: *const core::ffi::c_void, size: u32) -> i32; }
    ui.window().with_winit_window(|win| {
        win.set_undecorated_shadow(true);
        if let Ok(h) = win.window_handle() {
            if let RawWindowHandle::Win32(h) = h.as_raw() {
                let round: u32 = 2; // DWMWA_WINDOW_CORNER_PREFERENCE = DWMWCP_ROUND
                unsafe { DwmSetWindowAttribute(h.hwnd.get(), 33, &round as *const u32 as _, 4) };
            }
        }
    });
}

slint::include_modules!();

fn m<T: Clone + 'static>(v: Vec<T>) -> ModelRc<T> { ModelRc::new(VecModel::from(v)) }

fn to_image(pm: &resvg::tiny_skia::Pixmap) -> Image {
    let buf = SharedPixelBuffer::<Rgba8Pixel>::clone_from_slice(pm.data(), pm.width(), pm.height());
    Image::from_rgba8_premultiplied(buf)
}

fn main() -> Result<(), slint::PlatformError> {
    if let Ok(d) = std::env::var("VESPER_DUMP") { app::dump(&d); return Ok(()); }
    updater::clean_up();
    // VESPER_VERIFY=file,sigfile: checks a release file against the update key, writes the answer to %TEMP%\vesper-verify.txt
    if let Ok(v) = std::env::var("VESPER_VERIFY") {
        let (f, sg) = v.split_once(',').unwrap_or((&v, ""));
        let r = match (std::fs::read(f), std::fs::read_to_string(sg)) { (Ok(d), Ok(s)) => updater::verify(&d, &s).map(|_| "signature ok".to_string()), _ => Err("could not read the files".into()) };
        let _ = std::fs::write(std::env::temp_dir().join("vesper-verify.txt"), format!("{r:?}"));
        return Ok(());
    }
    let ui = AppWindow::new()?;
    ui.window().set_size(slint::LogicalSize::new(1200.0, 760.0));
    let off = |k: &str| std::env::var("VESPER_DBG").map(|v| v.contains(k)).unwrap_or(false);
    ui.set_dbg_stars(!off("stars"));
    ui.set_dbg_snow(!off("snow"));
    let no_anim = off("anim");
    ui.global::<Theme>().set_dbg_glass(!off("glass"));
    let fps30 = off("60");
    ui.global::<Theme>().set_dbg_shadow(!off("shadow"));
    ui.set_dbg_paths(!off("paths"));
    ui.set_dbg_hills(!off("hills"));
    ui.set_dbg_empty(off("empty"));
    let no_blur = off("blur");
    app::init(&ui);
    // VESPER_PAGE=0..5 opens on that page, 6 opens What's new (for screenshots)
    // VESPER_TEST presses buttons (VESPER_TEST_WAIT ms after start, default 1500) that only read or ask (for checking the wiring): form, fabric, installed,
    // search, ask, update, console (sample lines, no game), collapse, rust (Mod Library on a Rust instance), cf, toast
    if let Ok(t) = std::env::var("VESPER_TEST") {
        let w = ui.as_weak();
        let wait = std::env::var("VESPER_TEST_WAIT").ok().and_then(|v| v.parse().ok()).unwrap_or(1500);
        slint::Timer::single_shot(std::time::Duration::from_millis(wait), move || {
            let Some(u) = w.upgrade() else { return };
            match t.as_str() {
                "form" => u.invoke_goo(0),
                "fabric" => { u.invoke_goo(0); u.set_form_loader(1); u.invoke_form_changed("loader".into()); }
                "installed" => { u.set_page(2); u.set_mod_tab(4); u.invoke_mod_search(); }
                "search" => { u.set_page(2); u.set_mod_tab(1); u.set_mod_query("faithful".into()); u.invoke_mod_search(); }
                "ask" => { u.set_page(1); u.invoke_instance_act(0, "delete".into()); }
                "update" => u.invoke_check_updates(),
                "console" => app::test_console(&u),
                "collapse" => { u.set_side_collapsed(true); }
                "rust" => app::test_rust_library(&u),
                "cf" => { u.set_page(2); u.set_mod_source(1); u.invoke_mod_search(); }
                "bedrock" => app::test_bedrock(&u, 0),
                "bedrockinstalled" => app::test_bedrock(&u, 6),
                "bedrockcard" => { app::test_bedrock(&u, 0); u.set_page(1); }
                "bedrockform" => { u.invoke_goo(0); u.set_form_edition(1); u.invoke_form_changed("edition".into()); }
                "toast" => app::test_toast(&u),
                "switch" => { u.set_page(1); }
                "light" => app::test_theme(&u, true, false), // shows Light without saving it
                "lightxmas" => app::test_theme(&u, true, true),
                "project" => app::test_project(&u, false),
                "horizonproject" => app::test_project(&u, true),
                _ => {}
            }
        });
    }
    if let Some(y) = std::env::var("VESPER_SCROLL").ok().and_then(|v| v.parse::<f32>().ok()) { ui.global::<Theme>().set_dbg_scroll(y); }
    if let Some(p) = std::env::var("VESPER_PAGE").ok().and_then(|v| v.parse::<i32>().ok()) { if p == 6 { ui.set_whats_new_open(true); } else { ui.set_page(p); } }
    let day_svg: [&[u8]; 13] = [include_bytes!("../../src/assets/day/sun-rays.svg"), include_bytes!("../../src/assets/day/sun.svg"),
        include_bytes!("../../src/assets/day/cloud-1.svg"), include_bytes!("../../src/assets/day/cloud-2.svg"), include_bytes!("../../src/assets/day/cloud-3.svg"),
        include_bytes!("../../src/assets/day/hills-back.svg"), include_bytes!("../../src/assets/day/hills-mid.svg"), include_bytes!("../../src/assets/day/hills-front.svg"),
        include_bytes!("../../src/assets/xmas/hills-back.svg"), include_bytes!("../../src/assets/xmas/hills-mid.svg"), include_bytes!("../../src/assets/xmas/hills-front.svg"),
        include_bytes!("../../src/assets/day/tree.svg"), include_bytes!("../../src/assets/xmas/tree.svg")];
    let scene = Rc::new(RefCell::new(background::Scene::new(Some(include_bytes!("../../src/assets/xmas/tree-night.svg")), &day_svg)));
    {
        // the sky's contents, made once; Slint animates them
        let s = scene.borrow();
        ui.set_stars(m(s.stars.iter().map(|x| Star { x: x.x, y: x.y, r: x.r, p: x.p, s: x.s, a: x.a }).collect()));
        ui.set_snow(m(s.snow.iter().map(|f| Flake { x: f.x, y: f.y, r: f.r, v: f.v, p: f.p, s: f.s, a: f.a }).collect()));
        ui.set_sparks(m(s.sparks.iter().map(|&(x, y, sz, p)| Spark { x, y, s: sz, p }).collect()));
        ui.set_clouds(m(s.clouds.iter().map(|c| Cloud { n: c.n as i32, x: c.x, y: c.y, w: c.w, h: c.h, v: c.v, a: c.a, par: c.par }).collect()));
        ui.set_motes(m(s.motes.iter().map(|f| Flake { x: f.x, y: f.y, r: f.r, v: f.v, p: f.p, s: f.s, a: f.a }).collect()));
    }

    let w = ui.as_weak();
    ui.on_drag(move || { if let Some(u) = w.upgrade() { u.window().with_winit_window(|win| { let _ = win.drag_window(); }); } });
    let w = ui.as_weak();
    ui.on_minimize(move || { if let Some(u) = w.upgrade() { u.window().set_minimized(true); } });
    let w = ui.as_weak();
    ui.on_maximize(move || { if let Some(u) = w.upgrade() { let m = u.window().is_maximized(); u.window().set_maximized(!m); } });
    ui.on_close_window(|| { let _ = slint::quit_event_loop(); });

    // Two clocks. The window's, 60 times a second, moves the stars, snow, moon and shooting star (one redraw each).
    // A worker thread's, 30 times a second, draws the slow parts in Rust (sky and glow, hills, trees and lights, and
    // the blurred copy for the glass), so that drawing never holds up a frame.
    let start = Instant::now();
    let size = std::sync::Arc::new(std::sync::Mutex::new((0u32, 0u32, 1f32)));
    let clock = slint::Timer::default();
    let w = ui.as_weak();
    let shared = size.clone();
    // the worker's latest pictures, picked up on the next tick so they don't cause redraws of their own
    type Pics = (Option<SharedPixelBuffer<Rgba8Pixel>>, SharedPixelBuffer<Rgba8Pixel>, Option<SharedPixelBuffer<Rgba8Pixel>>, f32, Option<SharedPixelBuffer<Rgba8Pixel>>, f32, f32, f32, bool, bool);
    let slot: std::sync::Arc<std::sync::Mutex<Option<Pics>>> = Default::default();
    let take = slot.clone();
    clock.start(slint::TimerMode::Repeated, std::time::Duration::from_millis(if fps30 { 33 } else { 16 }), move || {
        let Some(u) = w.upgrade() else { return };
        let win = u.window();
        *shared.lock().unwrap() = (win.size().width, win.size().height, win.scale_factor());
        if let Some((back, hills, blurred, hy, moon, sf, lw, lh, day, xmas)) = take.lock().unwrap().take() {
            // a theme switch shows here, with the first sky drawn in it
            app::show_theme(&u, day, xmas);
            let theme = u.global::<Theme>();
            if let Some(b) = back { theme.set_bg(Image::from_rgba8_premultiplied(b)); }
            theme.set_hills(Image::from_rgba8_premultiplied(hills));
            theme.set_hills_y(hy);
            if let Some(b) = blurred { theme.set_blurred(Image::from_rgba8_premultiplied(b)); }
            if let Some(m) = moon { theme.set_moon(Image::from_rgba8_premultiplied(m)); }
            theme.set_scale(sf);
            theme.set_win_w(lw);
            theme.set_win_h(lh);
        }
        if !no_anim { u.set_time(start.elapsed().as_secs_f32()); }
    });
    let mut scene = Rc::try_unwrap(scene).ok().expect("scene still shared").into_inner();
    if !no_blur {
        background::WORKER.store(true, std::sync::atomic::Ordering::Relaxed);
        std::thread::spawn(move || {
            let mut moon_ppu = 0f32;
            let period = std::time::Duration::from_micros(33_333);
            let mut next = Instant::now();
            loop {
                let (pw, ph, sf) = *size.lock().unwrap();
                if pw > 0 && ph > 0 {
                    scene.update(pw, ph, sf, start.elapsed().as_secs_f32());
                    let buf = |pm: &resvg::tiny_skia::Pixmap| SharedPixelBuffer::<Rgba8Pixel>::clone_from_slice(pm.data(), pm.width(), pm.height());
                    let (back, hills, blurred, hy) = (scene.new_back.then(|| buf(&scene.sharp)), buf(&scene.hills), scene.new_blur.then(|| buf(&scene.blurred)), scene.hills_y);
                    let (lw, lh) = (pw as f32 / sf, ph as f32 / sf);
                    let sc = (lw / 1500.0).max(lh / 900.0) * sf;
                    let moon = if (moon_ppu - sc).abs() > 0.001 { moon_ppu = sc; Some(buf(&background::Scene::moon_sprite(sc))) } else { None };
                    let mut g = slot.lock().unwrap();
                    let old = g.take();
                    let (back, blurred, moon) = match old { Some((ob, _, obl, _, om, ..)) => (back.or(ob), blurred.or(obl), moon.or(om)), None => (back, blurred, moon) };
                    *g = Some((back, hills, blurred, hy, moon, sf, lw, lh, scene.day, scene.xmas));
                }
                next += period;
                let now = Instant::now();
                if next > now { std::thread::sleep(next - now); } else { next = now; }
            }
        });
    }

    ui.show()?;
    #[cfg(windows)]
    round_corners(&ui);
    // and again once the window is up: on the first frames the window may not exist yet
    let w = ui.as_weak();
    slint::Timer::single_shot(std::time::Duration::from_millis(150), move || { if let Some(u) = w.upgrade() { round_corners(&u); } });
    slint::run_event_loop()
}
