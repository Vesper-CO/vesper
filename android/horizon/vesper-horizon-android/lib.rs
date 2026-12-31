//! Vesper for Android's entry into Horizon: `libvesper_horizon.so`.
//!
//! The app's game activity (android/app, GameActivity.java) is an `android.app.NativeActivity` in
//! a process of its own. Before the activity starts, `Horizon.prepare` (below) takes the game's
//! arguments and environment and sends its output to a log file. NativeActivity then starts
//! `android_main` on a thread of android-activity's, where winit's event loop must run. Horizon
//! wants a 136 MiB stack on the thread that runs the game, so that thread moves onto a stack
//! mapped here first, with a guard page below it (the same as Vesper for iOS).
//!
//! The rest are the touch controls' calls (Controls.java), on Android's UI thread: winit's
//! `vesper` module (prepare.py) queues their input for the game's loop. Game controllers
//! (Gamepad.java) go through vesper-android-glue, which Horizon reads as its pad.

use std::ffi::{CString, OsString, c_void};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicPtr, Ordering};

use jni::JNIEnv;
use jni::objects::{JClass, JDoubleArray, JObjectArray, JString};
use jni::sys::{JNI_FALSE, JNI_TRUE, jboolean, jdouble, jfloat, jint};
use winit::event::MouseButton;
use winit::keyboard::KeyCode;
use winit::platform::android::activity::AndroidApp;
use winit::platform::android::vesper as input;

/// The marker Horizon finds in the binary that runs the game (horizon-game's `main.rs` keeps it).
#[used]
static GAME_IDENTITY: [u8; horizon_game::GAME_IDENTITY.len()] = horizon_game::GAME_IDENTITY;

const STACK_BYTES: usize =
    horizon_guest_stack::GUEST_STACK_BYTES + 2 * horizon_guest_stack::HOST_HEADROOM;

/// The log file `Horizon.prepare` was given.
static LOG: OnceLock<CString> = OnceLock::new();
/// The Java VM and the game's activity (a global reference android-activity keeps while the
/// `AndroidApp` lives, which is until the process ends), for finishing it when the game ends.
static VM: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());
static ACTIVITY: AtomicPtr<c_void> = AtomicPtr::new(std::ptr::null_mut());

/// Sends this process's output (fds 1 and 2) to the log file, after what is already in it.
fn log_to_file(truncate: bool) {
    let Some(path) = LOG.get() else { return };
    let mode = if truncate { libc::O_TRUNC } else { libc::O_APPEND };
    // SAFETY: a NUL-terminated path; the descriptors are this process's.
    unsafe {
        let fd = libc::open(path.as_ptr(), libc::O_WRONLY | libc::O_CREAT | mode, 0o644);
        if fd >= 0 {
            libc::dup2(fd, 1);
            libc::dup2(fd, 2);
            libc::close(fd);
        }
    }
}

/// The game has ended, however it ended (`exit`, a panic, or `main` returning): finish the
/// activity (GameActivity.endGame, which also brings the launcher back), then end the process at
/// once. `finish` returns once Android has marked the activity finishing, so it doesn't start it again (a process that died with its activity open would be
/// started again, game and all). Waiting for onDestroy instead would hang: NativeActivity's UI
/// thread waits for this thread on the way there.
fn finish_and_end(code: i32) -> ! {
    // The launcher reads how the game ended from here (Game.java; no file means it crashed).
    if let Some(path) = std::env::var_os("VESPER_EXIT_FILE") {
        let _ = std::fs::write(path, code.to_string());
    }
    let activity = ACTIVITY.swap(std::ptr::null_mut(), Ordering::AcqRel);
    let vm = VM.load(Ordering::Acquire);
    if !activity.is_null() && !vm.is_null() {
        // SAFETY: the VM pointer is android-activity's JavaVM; the activity is a live global
        // reference (see VM above), borrowed here and not deleted.
        let finished = unsafe { jni::JavaVM::from_raw(vm.cast()) }.and_then(|vm| {
            let mut env = vm.attach_current_thread_permanently()?;
            let activity = unsafe { jni::objects::JObject::from_raw(activity.cast()) };
            env.call_method(&activity, "endGame", "()V", &[])?;
            Ok(())
        });
        if let Err(error) = finished {
            eprintln!("Vesper: couldn't finish the game's activity: {error}");
        }
    }
    // SAFETY: ends the process without running exit handlers or destructors, which other
    // threads of the game may still be using.
    unsafe { libc::_exit(code) }
}

/// Every `exit` in this library (Horizon's `std::process::exit` among them) comes here instead:
/// build.sh links with `--wrap=exit`.
#[unsafe(no_mangle)]
extern "C" fn __wrap_exit(code: libc::c_int) -> ! {
    eprintln!("Vesper: Horizon exited ({code})");
    finish_and_end(code);
}

/// android-activity calls this on its own thread once the activity is created.
#[unsafe(no_mangle)]
fn android_main(app: AndroidApp) {
    // android-activity sent stdout and stderr to logcat as the activity started: back to the file.
    log_to_file(false);
    VM.store(app.vm_as_ptr(), Ordering::Release);
    ACTIVITY.store(app.activity_as_ptr(), Ordering::Release);
    input::set_app(app);
    let code = run_on_game_stack();
    eprintln!("Vesper: Horizon ended ({code})");
    finish_and_end(code);
}

extern "C" fn run_game(_: *mut c_void) {
    // A panic must not unwind out through the stack switch below.
    let ended = std::panic::catch_unwind(|| {
        std::hint::black_box(&GAME_IDENTITY);
        horizon_game::register_builtin_mod(horizon_game::BuiltinMod {
            built: vesper_voice::BUILT,
            manifest_toml: vesper_voice::MANIFEST_TOML,
            entry: vesper_voice::entry,
            legacy_preferences: |_, _, _| {},
        });
        horizon_game::main();
    });
    if ended.is_err() {
        eprintln!("Horizon: the game panicked");
        finish_and_end(101);
    }
}

/// Runs the game on a stack of Horizon's size. Returns 1 if it could not start, 0 when it ended.
fn run_on_game_stack() -> i32 {
    // SAFETY: sysconf has no preconditions.
    let page = unsafe { libc::sysconf(libc::_SC_PAGESIZE) }.max(16384) as usize;
    let size = STACK_BYTES + page;
    // SAFETY: a fresh anonymous private mapping; nothing else refers to it.
    let base = unsafe {
        libc::mmap(
            std::ptr::null_mut(),
            size,
            libc::PROT_READ | libc::PROT_WRITE,
            libc::MAP_PRIVATE | libc::MAP_ANONYMOUS,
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
    // Horizon's stack check (horizon-guest-stack, prepare.py) measures this thread by these bounds.
    horizon_guest_stack::VESPER_STACK[0].store(base as usize + page, Ordering::Release);
    horizon_guest_stack::VESPER_STACK[1].store(top, Ordering::Release);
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

// ---------- xyz.playvesper.android.Horizon ----------

fn strings(env: &mut JNIEnv, array: &JObjectArray) -> Vec<String> {
    let n = env.get_array_length(array).unwrap_or(0);
    let mut out = Vec::with_capacity(n.max(0) as usize);
    for i in 0..n {
        let Ok(item) = env.get_object_array_element(array, i) else { continue };
        let s = JString::from(item);
        if let Ok(v) = env.get_string(&s) {
            out.push(String::from(v));
        }
    }
    out
}

/// Before the game activity starts: the game's arguments (without a program name), its
/// environment as NAME=value strings, and the file its output goes to.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_prepare<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    args: JObjectArray<'l>,
    vars: JObjectArray<'l>,
    log: JString<'l>,
) {
    if let Ok(path) = env.get_string(&log).map(String::from) {
        if let Ok(path) = CString::new(path) {
            let _ = LOG.set(path);
            log_to_file(true);
        }
    }
    for var in strings(&mut env, &vars) {
        if let Some((name, value)) = var.split_once('=') {
            // SAFETY: the game hasn't started: no other thread of this library reads the
            // environment yet.
            unsafe { std::env::set_var(name, value) };
        }
    }
    let args = strings(&mut env, &args);
    eprintln!("Vesper: starting Horizon: {}", args.join(" "));
    vesper_android_glue::set_args(args.into_iter().map(OsString::from).collect());
}

/// The keys the controls press, by index; GameInput.java's K_ constants and TouchLayout.Keys have the same order.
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
    // Vesper Zoom's key: the touch controls hold it while two fingers pinch.
    KeyCode::KeyC,
    // For custom buttons in the touch controls' layout (TouchLayout.Keys names them, in this order).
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
    KeyCode::ArrowUp,
    KeyCode::ArrowDown,
    KeyCode::ArrowLeft,
    KeyCode::ArrowRight,
    KeyCode::AltLeft,
    KeyCode::Minus,
    KeyCode::Equal,
    KeyCode::Comma,
    KeyCode::Period,
    KeyCode::Semicolon,
    KeyCode::BracketLeft,
    KeyCode::BracketRight,
    KeyCode::Backquote,
    KeyCode::Quote,
    KeyCode::Backslash,
    KeyCode::Delete,
    KeyCode::Insert,
    KeyCode::Home,
    KeyCode::End,
    KeyCode::PageUp,
    KeyCode::PageDown,
    KeyCode::CapsLock,
];

#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_key(
    _env: JNIEnv,
    _class: JClass,
    key: jint,
    pressed: jboolean,
) {
    if let Some(&code) = usize::try_from(key).ok().and_then(|k| KEYS.get(k)) {
        input::key(code, pressed != JNI_FALSE);
    }
}

/// 0 left (attack, break), 1 right (use, place), 2 middle (pick block).
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_mouseButton(
    _env: JNIEnv,
    _class: JClass,
    button: jint,
    pressed: jboolean,
) {
    let button = match button {
        0 => MouseButton::Left,
        1 => MouseButton::Right,
        _ => MouseButton::Middle,
    };
    input::mouse_button(button, pressed != JNI_FALSE);
}

/// Looking around: raw mouse movement, in mouse counts.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_look(
    _env: JNIEnv,
    _class: JClass,
    dx: jdouble,
    dy: jdouble,
) {
    input::mouse_motion(dx, dy);
}

/// The pointer in menus, in the game window's pixels.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_pointer(
    _env: JNIEnv,
    _class: JClass,
    x: jdouble,
    y: jdouble,
) {
    input::cursor(x, y);
}

/// Lines scrolled: positive is up (the hotbar's previous slot, a list's top).
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_scroll(
    _env: JNIEnv,
    _class: JClass,
    lines: jfloat,
) {
    input::scroll(0.0, lines);
}

/// Text typed on the on-screen keyboard: world names, server addresses, chat.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_text<'l>(
    mut env: JNIEnv<'l>,
    _class: JClass<'l>,
    text: JString<'l>,
) {
    if let Ok(text) = env.get_string(&text).map(String::from) {
        input::text(&text);
    }
}

/// What the crosshair is on: 0 nothing, 1 a block, 2 an entity.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_target(
    _env: JNIEnv,
    _class: JClass,
) -> jint {
    jint::from(vesper_android_glue::target())
}

/// Whether holding the screen should use the item in hand (eat, drink, block, draw a bow) rather than break.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_holdUses(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    if vesper_android_glue::hold_uses() { JNI_TRUE } else { JNI_FALSE }
}

/// Where the player put the hotbar: its left, top and width as fractions of the screen, for the game to
/// draw it (and the hearts, food and experience with it) there. A width of 0: where the game puts it.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_hotbarPlace(
    _env: JNIEnv,
    _class: JClass,
    left: jfloat,
    top: jfloat,
    width: jfloat,
) {
    vesper_android_glue::set_hotbar_place((width > 0.0).then_some([left, top, width]));
}

/// Whether the game's Key Binds screen waits for a key: the touch buttons show over the menu to press one.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_keyWanted(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    if vesper_android_glue::key_wanted() { JNI_TRUE } else { JNI_FALSE }
}

/// Whether the game holds the pointer (playing) rather than showing a menu.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_captured(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    if input::captured() { JNI_TRUE } else { JNI_FALSE }
}

/// The controls' window takes the focus for the keyboard, or gives it back.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_overlayFocus(
    _env: JNIEnv,
    _class: JClass,
    focused: jboolean,
) {
    input::overlay_focus(focused != JNI_FALSE);
}

/// Whether a text box has focus (the controls then bring up the keyboard).
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_textFocused(
    _env: JNIEnv,
    _class: JClass,
) -> jboolean {
    let voice = vesper_voice::phone::state() & vesper_voice::phone::TYPING != 0;
    if input::ime_allowed() || voice { JNI_TRUE } else { JNI_FALSE }
}

/// Voice chat's state for the controls, as the bits in vesper-voice's `phone`.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_voiceState(_env: JNIEnv, _class: JClass) -> jint {
    vesper_voice::phone::state() as jint
}

/// The microphone: 1 allowed, 2 not allowed, 0 not known.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_voiceMic(_env: JNIEnv, _class: JClass, answer: jint) {
    vesper_voice::phone::set_allowed(answer as u8);
}

/// The Talk button: the microphone on or off.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_voiceTalk(_env: JNIEnv, _class: JClass, on: jboolean) {
    vesper_voice::phone::talk(on != JNI_FALSE);
}

/// The Voice button: the voice chat's menu.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_voiceMenu(_env: JNIEnv, _class: JClass) {
    vesper_voice::phone::menu();
}

/// The focused text box in the window's pixels, into `out` (x, y, width, height); false when no
/// box has focus or the game hasn't said where it is.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_textArea<'l>(
    env: JNIEnv<'l>,
    _class: JClass<'l>,
    out: JDoubleArray<'l>,
) -> jboolean {
    let Some(area) = input::ime_area() else { return JNI_FALSE };
    if out.is_null() {
        return JNI_FALSE;
    }
    match env.set_double_array_region(&out, 0, &area) {
        Ok(()) => JNI_TRUE,
        Err(_) => JNI_FALSE,
    }
}

/// A game controller's state (Gamepad.java): `buttons` as Horizon's `Button` bits, sticks with
/// right and up positive (-1 to 1), triggers 0 to 1. Horizon reads it as its hardware pad.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_pad(
    _env: JNIEnv,
    _class: JClass,
    buttons: jint,
    lx: jfloat,
    ly: jfloat,
    rx: jfloat,
    ry: jfloat,
    lt: jfloat,
    rt: jfloat,
) {
    let unit = |v: f32| if v.is_finite() { v.clamp(-1.0, 1.0) } else { 0.0 };
    vesper_android_glue::set_pad(vesper_android_glue::Pad {
        buttons: buttons as u32,
        left: [unit(lx), unit(ly)],
        right: [unit(rx), unit(ry)],
        triggers: [unit(lt).max(0.0), unit(rt).max(0.0)],
    });
}

/// A controller connected (`family`: 0 unknown, 1 Xbox, 2 PlayStation, 3 Nintendo) or disconnected,
/// for the game's notice and its button glyphs.
#[unsafe(no_mangle)]
pub extern "system" fn Java_xyz_playvesper_android_Horizon_padConnected(
    _env: JNIEnv,
    _class: JClass,
    connected: jboolean,
    family: jint,
) {
    vesper_android_glue::pad_changed(if connected != JNI_FALSE {
        vesper_android_glue::PadChange::Connected(u8::try_from(family).unwrap_or(0))
    } else {
        vesper_android_glue::PadChange::Disconnected
    });
}
