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
    vesper_target::on_open_folder(open_folder);
    horizon_mod_host::exit_if_compile_child();
    let startup = horizon_client::entry::prepare();
    let (mods, built) = chosen_mods(&enabled_mods());
    horizon_mod_host::register_builtin(horizon_mod_host::BuiltinMod {
        built: vesper_voice::BUILT,
        manifest_toml: vesper_voice::MANIFEST_TOML,
        entry: vesper_voice::entry,
        legacy_preferences: |_, _, _| {},
    });
    horizon_mod_host::main_with(mods, &[], built, startup);
}

/// The game's Open Pack Folder: the folder in the Files app (VesperHorizon.m).
fn open_folder(path: &std::path::Path) {
    unsafe extern "C" {
        fn vesper_horizon_open_folder(path: *const std::ffi::c_char);
    }
    let Some(path) = path.to_str().and_then(|p| std::ffi::CString::new(p).ok()) else {
        return;
    };
    // SAFETY: a NUL-terminated string that outlives the call; the app only reads it.
    unsafe { vesper_horizon_open_folder(path.as_ptr()) };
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

/// The keys the controls press, by index; VesperControlsLayout.m's KeyTable has the same order (and the
/// first 27, VesperHorizonControls.m's VHKey). New keys go at the end.
const KEYS: [KeyCode; 78] = [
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
    // The keys a custom key button in the layout editor can press.
    KeyCode::KeyB,
    KeyCode::KeyF,
    KeyCode::KeyG,
    KeyCode::KeyH,
    KeyCode::KeyI,
    KeyCode::KeyJ,
    KeyCode::KeyK,
    KeyCode::KeyL,
    KeyCode::KeyM,
    KeyCode::KeyN,
    KeyCode::KeyO,
    KeyCode::KeyP,
    KeyCode::KeyR,
    KeyCode::KeyU,
    KeyCode::KeyV,
    KeyCode::KeyX,
    KeyCode::KeyY,
    KeyCode::KeyZ,
    KeyCode::Digit0,
    KeyCode::F1,
    KeyCode::F2,
    KeyCode::F4,
    KeyCode::F6,
    KeyCode::F7,
    KeyCode::F8,
    KeyCode::F9,
    KeyCode::F10,
    KeyCode::F11,
    KeyCode::F12,
    KeyCode::AltLeft,
    KeyCode::ArrowUp,
    KeyCode::ArrowDown,
    KeyCode::ArrowLeft,
    KeyCode::ArrowRight,
    KeyCode::Minus,
    KeyCode::Equal,
    KeyCode::BracketLeft,
    KeyCode::BracketRight,
    KeyCode::Backquote,
    KeyCode::Comma,
    KeyCode::Period,
    KeyCode::Semicolon,
    KeyCode::Quote,
    KeyCode::Backslash,
    KeyCode::Delete,
    KeyCode::Home,
    KeyCode::End,
    KeyCode::PageUp,
    KeyCode::PageDown,
    KeyCode::Insert,
    KeyCode::CapsLock,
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

/// Whether holding the screen should use the item in hand (eat, drink, block, draw a bow) rather than break.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_hold_uses() -> bool {
    vesper_target::hold_uses()
}

/// The hotbar's selected slot (written to `selected`) and its filled slots (bit i for slot i),
/// for the hotbar slot buttons.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vesper_horizon_hotbar(selected: *mut u8) -> u16 {
    let (slot, filled) = vesper_target::hotbar();
    if !selected.is_null() {
        unsafe { *selected = slot };
    }
    filled
}

/// The hotbar slot buttons on the screen: `count` of {slot, centre x, centre y, width, height}, the
/// last four fractions of the screen. The game draws each slot's item in its button.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vesper_horizon_set_slot_buttons(buttons: *const f32, count: usize) {
    let list = if buttons.is_null() || count == 0 {
        Vec::new()
    } else {
        let raw = unsafe { std::slice::from_raw_parts(buttons, count * 5) };
        raw.chunks_exact(5).map(|c| [c[0], c[1], c[2], c[3], c[4]]).collect()
    };
    vesper_target::set_slot_buttons(list);
}

/// Where the player put the hotbar: its left, top and width as fractions of the screen, for the game to
/// draw it (and the hearts, food and experience with it) there. A width of 0: where the game puts it.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_set_hotbar_place(left: f32, top: f32, width: f32) {
    vesper_target::set_hotbar_place((width > 0.0).then_some([left, top, width]));
}

/// Whether the game's Key Binds screen waits for a key: the touch buttons show over the menu to press one.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_key_wanted() -> bool {
    vesper_target::key_wanted()
}

/// Studio's free camera: flags (1 it flies, 2 a top bar menu is open), and the fractions of the
/// screen Studio's top bar and timeline cover into `out` (top, bottom).
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vesper_horizon_studio(out: *mut f32) -> u8 {
    let (flags, top, bottom) = vesper_target::studio();
    if !out.is_null() {
        // SAFETY: the caller passes room for two floats.
        unsafe {
            *out = top;
            *out.add(1) = bottom;
        }
    }
    flags
}

/// Whether a text box has focus (so the keyboard may be shown again after Return hid it).
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_text_focused() -> bool {
    input::ime_allowed() || vesper_voice::phone::state() & vesper_voice::phone::TYPING != 0
}

/// Voice chat's state for the app (VesperVoice.m), as the bits in vesper-voice's `phone`.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_voice_state() -> u32 {
    vesper_voice::phone::state()
}

/// The microphone: 1 allowed and ready, 2 not allowed, 0 not known.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_voice_mic(answer: u8) {
    vesper_voice::phone::set_allowed(answer);
}

/// The Talk button: the microphone on or off.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_voice_talk(on: bool) {
    vesper_voice::phone::talk(on);
}

/// The Voice button: the voice chat's menu.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_voice_menu() {
    vesper_voice::phone::menu();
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

/// A game controller's state (VesperGamepad.m): `buttons` as Horizon's `Button` bits, sticks with
/// right and up positive (-1 to 1), triggers 0 to 1. Horizon reads it as its hardware pad.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_pad(buttons: u32, lx: f32, ly: f32, rx: f32, ry: f32, lt: f32, rt: f32) {
    let unit = |v: f32| if v.is_finite() { v.clamp(-1.0, 1.0) } else { 0.0 };
    vesper_target::set_pad(vesper_target::Pad {
        buttons,
        left: [unit(lx), unit(ly)],
        right: [unit(rx), unit(ry)],
        triggers: [unit(lt).max(0.0), unit(rt).max(0.0)],
    });
}

/// A controller connected (`family`: 0 unknown, 1 Xbox, 2 PlayStation, 3 Nintendo) or disconnected,
/// for the game's notice and its button glyphs.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_pad_connected(connected: bool, family: u8) {
    vesper_target::pad_changed(if connected {
        vesper_target::PadChange::Connected(family)
    } else {
        vesper_target::PadChange::Disconnected
    });
}

/// Whether the game holds the pointer (playing) rather than showing a menu.
#[unsafe(no_mangle)]
pub extern "C" fn vesper_horizon_captured() -> bool {
    input::captured()
}

// "Build on this iPhone": vesper_prepare, horizon-prepare in the app (vesper-prepare/entry.rs, copied by prepare.py).
include!("prepare_entry.rs");
// Java's files out of java.zip (vesper-prepare/unpack.rs).
include!("unpack.rs");
