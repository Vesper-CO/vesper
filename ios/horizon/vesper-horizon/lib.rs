//! Vesper's iOS entry into Horizon.
//!
//! The Vesper app (Objective-C) calls `vesper_horizon_main` on the main thread, from a run loop
//! timer, after it set the game's arguments (`_NSGetArgv`) and environment. Horizon's window
//! (winit, patched by `prepare.py`) attaches to the running app and the main run loop runs on
//! inside, so the call does not return while the game runs.
//!
//! Horizon wants a 136 MiB stack on the thread that runs the game; iOS gives the main thread
//! 1 MiB. So the main thread moves onto a stack mapped here first, with a guard page below it.

use std::ffi::c_void;

/// The marker Horizon finds in the binary that runs the game (horizon-game's `main.rs` keeps it).
#[used]
static GAME_IDENTITY: [u8; horizon_game::GAME_IDENTITY.len()] = horizon_game::GAME_IDENTITY;

const STACK_BYTES: usize =
    horizon_guest_stack::GUEST_STACK_BYTES + 2 * horizon_guest_stack::HOST_HEADROOM;

extern "C" fn run_game(_: *mut c_void) {
    // A panic must not unwind out through the stack switch below.
    let ended = std::panic::catch_unwind(|| {
        std::hint::black_box(&GAME_IDENTITY);
        start_game();
    });
    if ended.is_err() {
        eprintln!("Horizon: the game panicked");
        std::process::abort();
    }
}

/// horizon_game::main, with the native mods compiled into this game (vesper-native-mods) that the
/// player turned on: Horizon's launcher-made games start the same way, with their mods' entries
/// and `BuiltMod` list. Each mod's package is in Vesper.app/horizon-native-mods/<id>/, beside the
/// executable, where Horizon reads it.
fn start_game() {
    horizon_guest_stack::prepare_main();
    horizon_mod_host::exit_if_compile_child();
    let startup = horizon_client::entry::prepare();
    let (mods, built) = chosen_mods(&enabled_mods());
    horizon_mod_host::main_with(mods, &[], built, startup);
}

/// The compiled-in mods among `on`, as entries and the matching `BuiltMod` list.
fn chosen_mods(
    on: &std::collections::BTreeSet<String>,
) -> (Vec<mod_api::ModEntry>, &'static [mod_api::__private::native::BuiltMod]) {
    let mut entries = Vec::new();
    let mut built = Vec::new();
    for m in vesper_native_mods::ALL.iter().filter(|m| on.contains(m.id)) {
        entries.push(mod_api::ModEntry::new(m.id, (m.hooks)()));
        built.push(mod_api::__private::native::BuiltMod { id: m.id, version: m.version, side: m.side });
    }
    if !built.is_empty() {
        let ids: Vec<_> = built.iter().map(|b| b.id).collect();
        eprintln!("Vesper: native mods on: {}", ids.join(", "));
    }
    (entries, Box::leak(built.into_boxed_slice()))
}

/// The mods turned on in the game folder's horizon-mods.txt (`mod.<id>:true`), the file Vesper's
/// Library and the game's own Mods screen write. A compiled-in mod is off until turned on, unlike
/// on desktop, where Horizon's launcher builds only the mods that are on.
fn enabled_mods() -> std::collections::BTreeSet<String> {
    let mut args = std::env::args();
    let mut dir = None;
    while let Some(arg) = args.next() {
        if arg == "--game-dir" {
            dir = args.next();
        }
    }
    let Some(dir) = dir else { return Default::default() };
    let text = std::fs::read_to_string(std::path::Path::new(&dir).join("horizon-mods.txt")).unwrap_or_default();
    text.lines()
        .filter_map(|line| line.trim().strip_prefix("mod.")?.strip_suffix(":true"))
        .map(str::to_owned)
        .collect()
}

/// Runs the game. Returns only if it could not start (1) or if the game ended (0).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_main() -> i32 {
    // SAFETY: sysconf has no preconditions.
    let page = unsafe { libc::sysconf(libc::_SC_PAGESIZE) }.max(16384) as usize;
    let size = STACK_BYTES + page;
    // SAFETY: a fresh anonymous private mapping; nothing else refers to it.
    let base = unsafe {
        libc::mmap(
            std::ptr::null_mut(),
            size,
            libc::PROT_READ | libc::PROT_WRITE,
            libc::MAP_PRIVATE | libc::MAP_ANON,
            -1,
            0,
        )
    };
    if base == libc::MAP_FAILED {
        eprintln!("Horizon: could not map the game's stack");
        return 1;
    }
    // SAFETY: the lowest page of the mapping above becomes the guard.
    if unsafe { libc::mprotect(base, page, libc::PROT_NONE) } != 0 {
        eprintln!("Horizon: could not guard the game's stack");
        return 1;
    }
    let top = (base as usize + size) & !15;
    // Where the main stack is left: Vesper's page runs there again while the game is paused.
    let here: usize;
    // SAFETY: reads sp only.
    unsafe { std::arch::asm!("mov {}, sp", out(reg) here) };
    input::set_main_stack(here);
    // SAFETY: switches sp to the top of the mapping (16-byte aligned, AAPCS64), calls run_game
    // there with x0 = null, and puts sp back from x20, which the callee preserves. The mapping
    // is never unmapped: the game may keep pointers into its stack until the process ends.
    unsafe {
        std::arch::asm!(
            "mov x20, sp",
            "mov sp, {top}",
            "blr {f}",
            "mov sp, x20",
            top = in(reg) top,
            f = in(reg) run_game as extern "C" fn(*mut c_void),
            in("x0") std::ptr::null_mut::<c_void>(),
            out("x20") _,
            clobber_abi("C"),
        );
    }
    0
}

// ---------- input from Vesper's on-screen controls (VesperHorizon.m), main thread only ----------

use winit::event::MouseButton;
use winit::keyboard::KeyCode;
use winit::platform::ios::vesper as input;

/// The keys the controls press, by index; VesperHorizon.h's VesperHorizonKey has the same order.
const KEYS: [KeyCode; 27] = [
    KeyCode::KeyW,
    KeyCode::KeyA,
    KeyCode::KeyS,
    KeyCode::KeyD,
    KeyCode::Space,
    KeyCode::ShiftLeft,
    KeyCode::ControlLeft,
    KeyCode::KeyE,
    KeyCode::KeyQ,
    KeyCode::Escape,
    KeyCode::Digit1,
    KeyCode::Digit2,
    KeyCode::Digit3,
    KeyCode::Digit4,
    KeyCode::Digit5,
    KeyCode::Digit6,
    KeyCode::Digit7,
    KeyCode::Digit8,
    KeyCode::Digit9,
    KeyCode::Enter,
    KeyCode::KeyT,
    KeyCode::F5,
    KeyCode::Slash,
    KeyCode::F3,
    KeyCode::Tab,
    KeyCode::Backspace,
    // Vesper Zoom's key (vesper-mods/vesper_zoom): the touch controls hold it while two fingers pinch.
    KeyCode::KeyC,
];

/// Play after Quit Game: the game takes the main run loop back from Vesper's page.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_resume() {
    input::resume();
}

/// The game's window has focus (true) or lost it.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_focused(focused: bool) {
    input::focused(focused);
}

#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_key(key: u32, pressed: bool) {
    if let Some(&code) = KEYS.get(key as usize) {
        input::key(code, pressed);
    }
}

/// 0 left (attack, break), 1 right (use, place), 2 middle (pick block).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_mouse_button(button: u32, pressed: bool) {
    let button = match button {
        0 => MouseButton::Left,
        1 => MouseButton::Right,
        _ => MouseButton::Middle,
    };
    input::mouse_button(button, pressed);
}

/// Looking around: raw mouse movement, in mouse counts.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_look(dx: f64, dy: f64) {
    input::mouse_motion(dx, dy);
}

/// The pointer in menus, in the game view's physical pixels.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_pointer(x: f64, y: f64) {
    input::cursor(x, y);
}

/// Lines scrolled: positive is up (the hotbar's previous slot, a list's top).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_scroll(lines: f32) {
    input::scroll(0.0, lines);
}

/// Text typed on the on-screen keyboard (UTF-8, NUL-terminated): world names, server addresses, chat.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_text(text: *const std::ffi::c_char) {
    if text.is_null() {
        return;
    }
    // SAFETY: the caller passes a NUL-terminated string that lives for the call.
    let text = unsafe { std::ffi::CStr::from_ptr(text) };
    if let Ok(text) = text.to_str() {
        input::text(text);
    }
}

/// Whether `signature` (a minisign signature file's text) signs `data` with `key` (a minisign
/// public key, base64), for Horizon mod library downloads (VesperHorizonMods.m) from projects
/// that sign their files. Anything unreadable is a failed check.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_minisign_verify(
    data: *const u8,
    len: usize,
    key: *const std::ffi::c_char,
    signature: *const std::ffi::c_char,
) -> bool {
    if data.is_null() || key.is_null() || signature.is_null() {
        return false;
    }
    // SAFETY: the caller passes `len` readable bytes and two NUL-terminated strings, all live
    // for the call.
    let (data, key, signature) = unsafe {
        (
            std::slice::from_raw_parts(data, len),
            std::ffi::CStr::from_ptr(key),
            std::ffi::CStr::from_ptr(signature),
        )
    };
    minisign_ok(data, key.to_str().unwrap_or(""), signature.to_str().unwrap_or(""))
}

fn minisign_ok(data: &[u8], key: &str, signature: &str) -> bool {
    let Ok(key) = minisign_verify::PublicKey::from_base64(key.trim()) else {
        return false;
    };
    let Ok(signature) = minisign_verify::Signature::decode(signature) else {
        return false;
    };
    key.verify(data, &signature, true).is_ok()
}

/// What the crosshair is on, 0 nothing, 1 a block, 2 an entity (vesper-target, set by Horizon
/// each client tick), for a tap to hit or use.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_target() -> u8 {
    vesper_target::get()
}

/// Whether a text box has focus (so the keyboard may be shown again after Return hid it).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_text_focused() -> bool {
    input::ime_allowed()
}

/// The focused text box in the game view's physical pixels, into `out` (x, y, width, height);
/// false when no box has focus or the game hasn't said where it is.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_text_area(out: *mut f64) -> bool {
    let Some(area) = input::ime_area() else { return false };
    if out.is_null() {
        return false;
    }
    // SAFETY: the caller passes room for four doubles.
    unsafe { std::ptr::copy_nonoverlapping(area.as_ptr(), out, 4) };
    true
}

/// Whether the game holds the pointer (playing) rather than showing a menu.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_captured() -> bool {
    input::captured()
}

// ---------- "Build on this iPhone": horizon-prepare in the app ----------

/// Prepares the game's resources on the phone, as desktop Vesper runs `horizon-prepare --prepare --server-jar <jar>
/// --minecraft-dir <dir> --output <output> --complete --progress json`: `root` is a writable copy of the preparer's
/// folder (research-lock.json, the exporters), `minecraft` the game files Vesper downloaded from Mojang. The Java steps
/// run in the app's JVM one at a time (VesperJava.m). `report` gets each log line (`fraction` < 0) and the fraction
/// done. Returns NULL when it worked, else the error; free it with `vesper_prepare_free`.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_prepare(
    root: *const std::ffi::c_char,
    server_jar: *const std::ffi::c_char,
    minecraft: *const std::ffi::c_char,
    output: *const std::ffi::c_char,
    report: extern "C" fn(f64, *const std::ffi::c_char),
) -> *mut std::ffi::c_char {
    use std::ffi::{CStr, CString};
    use std::path::PathBuf;
    let path = |p: *const std::ffi::c_char| PathBuf::from(unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned());
    let say = |fraction: f64, text: &str| {
        let text = CString::new(text.replace('\0', "")).unwrap_or_default();
        report(fraction, text.as_ptr());
    };
    // One JVM, one step at a time: the phone's memory, and System.out is the JVM's (Host.java).
    unsafe { std::env::set_var("HORIZON_PREPARE_JOBS", "1") };
    let options = horizon_prepare::Options {
        root: path(root),
        import: true,
        minecraft_dir: Some(path(minecraft)),
        server_jar: Some(path(server_jar)),
        java_home: None,
        inputs: Default::default(),
        output: Some(path(output)),
    };
    let log = |line: &str| say(-1.0, line);
    let progress = |fraction: f32| say(f64::from(fraction) * 0.9, "");
    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let resources = horizon_prepare::prepare_with_progress(&options, &log, &progress)?;
        // --complete: the sounds, then nothing may be missing
        horizon_prepare::add_assets(
            "sounds",
            &options.root,
            Some(&resources),
            options.minecraft_dir.as_deref(),
            &options.inputs,
            &log,
        )?;
        let lacking = horizon_prepare::check(&options.root, &resources)?;
        if !lacking.is_empty() {
            return Err(format!("the resources are not complete: {}", lacking.join("; ")));
        }
        say(1.0, "");
        Ok(())
    }));
    let error = match result {
        Ok(Ok(())) => return std::ptr::null_mut(),
        Ok(Err(e)) => e,
        Err(_) => "The preparer stopped unexpectedly".to_string(),
    };
    CString::new(error.replace('\0', "")).unwrap_or_default().into_raw()
}

#[unsafe(no_mangle)]
pub extern "C" fn vesper_prepare_free(text: *mut std::ffi::c_char) {
    if !text.is_null() {
        drop(unsafe { std::ffi::CString::from_raw(text) });
    }
}
