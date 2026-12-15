//! Vesper: input from Vesper's on-screen controls, delivered to the app as the keyboard and
//! mouse events a desktop sends. prepare.py copies this file into winit's iOS backend as
//! `platform_impl/ios/vesper.rs`; it is public as `winit::platform::ios::vesper`.
//! Every function must be called on the main thread.

use std::cell::Cell;

use objc2_foundation::MainThreadMarker;

use super::app_state::{self, EventWrapper};
use super::{KeyEventExtra, WindowId, DEVICE_ID};
use crate::dpi::PhysicalPosition;
use crate::event::{
    DeviceEvent, ElementState, Event, KeyEvent, MouseButton, MouseScrollDelta, TouchPhase,
    WindowEvent,
};
use crate::keyboard::{Key, KeyCode, KeyLocation, ModifiersState, NamedKey, NativeKey, NativeKeyCode, PhysicalKey};
use crate::window::WindowId as RootWindowId;

thread_local! {
    static WINDOW: Cell<Option<WindowId>> = const { Cell::new(None) };
    static CAPTURED: Cell<bool> = const { Cell::new(false) };
    static IME_ALLOWED: Cell<bool> = const { Cell::new(false) };
    static IME_AREA: Cell<Option<[f64; 4]>> = const { Cell::new(None) };
    static EXIT: Cell<bool> = const { Cell::new(false) };
    static QUIT_DONE: Cell<bool> = const { Cell::new(false) };
    static MODIFIERS: Cell<ModifiersState> = const { Cell::new(ModifiersState::empty()) };
    static PAUSED: Cell<bool> = const { Cell::new(false) };
    static MAIN_SP: Cell<usize> = const { Cell::new(0) };
}

// ---------- Quit Game: back to Vesper, with the game kept on its title screen ----------
//
// The game runs on a stack of its own (vesper-horizon), and so does the main run loop it runs.
// WebKit won't work on that stack, so while Vesper's page shows, the main run loop runs on the
// main thread's own stack again, below the frame that left it, and the game gets no events.

/// Where the main thread's own stack was left for the game's (vesper-horizon).
pub fn set_main_stack(sp: usize) {
    MAIN_SP.set(sp);
}

/// Vesper's page is showing: the game gets nothing until `resume`.
pub(crate) fn paused() -> bool {
    PAUSED.get()
}

fn stop_main_loop() {
    // SAFETY: CFRunLoopGetMain has no preconditions; stopping it makes CFRunLoopRun return.
    unsafe { core_foundation::runloop::CFRunLoopStop(core_foundation::runloop::CFRunLoopGetMain()) };
}

/// Quit Game on the title screen: the game lets its keys go, and Vesper's page comes back.
pub fn quit_to_vesper() {
    if MAIN_SP.get() == 0 || PAUSED.get() {
        return;
    }
    send(WindowEvent::Focused(false));
    PAUSED.set(true);
    extern "C" {
        fn vesper_horizon_paused();
    }
    // SAFETY: Vesper's own function (VesperHorizon.m), main thread; it does its work later.
    unsafe { vesper_horizon_paused() };
    stop_main_loop();
}

/// Play again: the game takes the main run loop back.
pub fn resume() {
    if PAUSED.replace(false) {
        stop_main_loop();
    }
}

/// The game is over for good: Vesper's page stays.
pub(crate) fn pause_for_good() {
    if MAIN_SP.get() != 0 {
        PAUSED.set(true);
    }
}

extern "C" fn paused_loop(_: *mut std::ffi::c_void) {
    while PAUSED.get() {
        // SAFETY: runs the main thread's run loop on the main thread.
        unsafe { core_foundation::runloop::CFRunLoopRun() };
    }
}

/// Runs the main run loop on the main thread's own stack while the game is paused.
pub(crate) fn run_paused() {
    let sp = MAIN_SP.get();
    if !PAUSED.get() || sp == 0 {
        return;
    }
    // Below the deepest frame on the main stack (vesper_horizon_main's), which nothing has used
    // since; a page kept free, and 16-byte aligned (AAPCS64).
    let top = (sp - 4096) & !15;
    // SAFETY: as vesper_horizon_main's switch: sp moves to `top`, paused_loop runs there with
    // x0 = null, and sp comes back from x20, which the callee preserves.
    #[cfg(target_arch = "aarch64")]
    unsafe {
        std::arch::asm!(
            "mov x20, sp",
            "mov sp, {top}",
            "blr {f}",
            "mov sp, x20",
            top = in(reg) top,
            f = in(reg) paused_loop as extern "C" fn(*mut std::ffi::c_void),
            in("x0") std::ptr::null_mut::<std::ffi::c_void>(),
            out("x20") _,
            clobber_abi("C"),
        );
    }
}

/// The window has focus again (Play), or lost it.
pub fn focused(focused: bool) {
    send(WindowEvent::Focused(focused));
}

/// The game asked to exit (Quit Game): stop the main run loop once, so the attached loop in
/// `EventLoop::run` shuts the game down outside any event and ends the app.
pub(crate) fn request_exit() {
    if !EXIT.replace(true) {
        // SAFETY: CFRunLoopGetMain has no preconditions; stopping it makes CFRunLoopRun return.
        unsafe { core_foundation::runloop::CFRunLoopStop(core_foundation::runloop::CFRunLoopGetMain()) };
    }
}

/// Whether the game asked to exit.
pub(crate) fn exit_requested() -> bool {
    EXIT.get()
}

/// The game wants text (a text box has focus) or no longer does (Window::set_ime_allowed).
pub(crate) fn set_ime_allowed(allowed: bool) {
    if allowed != IME_ALLOWED.get() {
        IME_AREA.set(None);
    }
    IME_ALLOWED.set(allowed);
}

/// Where the focused text box is, in the view's physical pixels (Window::set_ime_cursor_area).
pub(crate) fn set_ime_area(x: f64, y: f64, width: f64, height: f64) {
    IME_AREA.set(Some([x, y, width, height]));
}

/// Whether a text box has focus.
pub fn ime_allowed() -> bool {
    IME_ALLOWED.get()
}

/// The focused text box, in physical pixels (x, y, width, height), when the game said where.
pub fn ime_area() -> Option<[f64; 4]> {
    IME_AREA.get().filter(|_| IME_ALLOWED.get())
}

/// The game grabbed the pointer (playing) or let it go (a menu).
pub(crate) fn set_captured(captured: bool) {
    CAPTURED.set(captured);
}

/// Whether the game holds the pointer: the controls play, else they point and click.
pub fn captured() -> bool {
    CAPTURED.get()
}

/// The window the controls drive: the newest one winit made.
pub(crate) fn set_window(id: WindowId) {
    WINDOW.set(Some(id));
}

fn send(event: WindowEvent) {
    if PAUSED.get() {
        return;
    }
    let (Some(mtm), Some(id)) = (MainThreadMarker::new(), WINDOW.get()) else { return };
    app_state::handle_nonuser_events(
        mtm,
        std::iter::once(EventWrapper::StaticEvent(Event::WindowEvent {
            window_id: RootWindowId(id),
            event,
        })),
    );
}

fn logical(code: KeyCode) -> (Key, Option<&'static str>) {
    let letter = |s: &'static str| (Key::Character(s.into()), Some(s));
    let named = |k: NamedKey| (Key::Named(k), None::<&'static str>);
    match code {
        KeyCode::KeyA => letter("a"),
        KeyCode::KeyB => letter("b"),
        KeyCode::KeyC => letter("c"),
        KeyCode::KeyD => letter("d"),
        KeyCode::KeyE => letter("e"),
        KeyCode::KeyF => letter("f"),
        KeyCode::KeyG => letter("g"),
        KeyCode::KeyH => letter("h"),
        KeyCode::KeyI => letter("i"),
        KeyCode::KeyJ => letter("j"),
        KeyCode::KeyK => letter("k"),
        KeyCode::KeyL => letter("l"),
        KeyCode::KeyM => letter("m"),
        KeyCode::KeyN => letter("n"),
        KeyCode::KeyO => letter("o"),
        KeyCode::KeyP => letter("p"),
        KeyCode::KeyQ => letter("q"),
        KeyCode::KeyR => letter("r"),
        KeyCode::KeyS => letter("s"),
        KeyCode::KeyT => letter("t"),
        KeyCode::KeyU => letter("u"),
        KeyCode::KeyV => letter("v"),
        KeyCode::KeyW => letter("w"),
        KeyCode::KeyX => letter("x"),
        KeyCode::KeyY => letter("y"),
        KeyCode::KeyZ => letter("z"),
        KeyCode::Digit0 => letter("0"),
        KeyCode::Digit1 => letter("1"),
        KeyCode::Digit2 => letter("2"),
        KeyCode::Digit3 => letter("3"),
        KeyCode::Digit4 => letter("4"),
        KeyCode::Digit5 => letter("5"),
        KeyCode::Digit6 => letter("6"),
        KeyCode::Digit7 => letter("7"),
        KeyCode::Digit8 => letter("8"),
        KeyCode::Digit9 => letter("9"),
        KeyCode::Slash => letter("/"),
        KeyCode::Minus => letter("-"),
        KeyCode::Equal => letter("="),
        KeyCode::BracketLeft => letter("["),
        KeyCode::BracketRight => letter("]"),
        KeyCode::Backquote => letter("`"),
        KeyCode::Comma => letter(","),
        KeyCode::Period => letter("."),
        KeyCode::Semicolon => letter(";"),
        KeyCode::Quote => letter("'"),
        KeyCode::Backslash => letter("\\"),
        KeyCode::Space => (Key::Named(NamedKey::Space), Some(" ")),
        KeyCode::Enter => (Key::Named(NamedKey::Enter), Some("\r")),
        KeyCode::ShiftLeft => named(NamedKey::Shift),
        KeyCode::ControlLeft => named(NamedKey::Control),
        KeyCode::AltLeft => named(NamedKey::Alt),
        KeyCode::Escape => named(NamedKey::Escape),
        KeyCode::Tab => named(NamedKey::Tab),
        KeyCode::Backspace => named(NamedKey::Backspace),
        KeyCode::Delete => named(NamedKey::Delete),
        KeyCode::Insert => named(NamedKey::Insert),
        KeyCode::Home => named(NamedKey::Home),
        KeyCode::End => named(NamedKey::End),
        KeyCode::PageUp => named(NamedKey::PageUp),
        KeyCode::PageDown => named(NamedKey::PageDown),
        KeyCode::CapsLock => named(NamedKey::CapsLock),
        KeyCode::ArrowUp => named(NamedKey::ArrowUp),
        KeyCode::ArrowDown => named(NamedKey::ArrowDown),
        KeyCode::ArrowLeft => named(NamedKey::ArrowLeft),
        KeyCode::ArrowRight => named(NamedKey::ArrowRight),
        KeyCode::F1 => named(NamedKey::F1),
        KeyCode::F2 => named(NamedKey::F2),
        KeyCode::F3 => named(NamedKey::F3),
        KeyCode::F4 => named(NamedKey::F4),
        KeyCode::F5 => named(NamedKey::F5),
        KeyCode::F6 => named(NamedKey::F6),
        KeyCode::F7 => named(NamedKey::F7),
        KeyCode::F8 => named(NamedKey::F8),
        KeyCode::F9 => named(NamedKey::F9),
        KeyCode::F10 => named(NamedKey::F10),
        KeyCode::F11 => named(NamedKey::F11),
        KeyCode::F12 => named(NamedKey::F12),
        _ => (Key::Unidentified(NativeKey::Unidentified), None),
    }
}

/// A key pressed or released, as on a hardware keyboard.
pub fn key(code: KeyCode, pressed: bool) {
    let (logical_key, text) = logical(code);
    let location = match code {
        KeyCode::ShiftLeft | KeyCode::ControlLeft | KeyCode::AltLeft => KeyLocation::Left,
        _ => KeyLocation::Standard,
    };
    send(WindowEvent::KeyboardInput {
        device_id: DEVICE_ID,
        event: KeyEvent {
            physical_key: PhysicalKey::Code(code),
            logical_key,
            text: if pressed { text.map(Into::into) } else { None },
            location,
            state: if pressed { ElementState::Pressed } else { ElementState::Released },
            repeat: false,
            platform_specific: KeyEventExtra {},
        },
        is_synthetic: false,
    });
    // A keyboard also reports Shift, Control and Alt as modifiers. Horizon lets sneak and sprint go
    // when the modifiers say Shift or Control is up, so the Sneak button must report them too.
    let bit = match code {
        KeyCode::ShiftLeft => ModifiersState::SHIFT,
        KeyCode::ControlLeft => ModifiersState::CONTROL,
        KeyCode::AltLeft => ModifiersState::ALT,
        _ => return,
    };
    let mut state = MODIFIERS.get();
    state.set(bit, pressed);
    MODIFIERS.set(state);
    send(WindowEvent::ModifiersChanged(state.into()));
}

/// True once, when the loop first sees Quit Game: the game is shut down a single time.
pub(crate) fn quit_done() -> bool {
    QUIT_DONE.replace(true)
}

/// Typed text, one key press and release per character, carrying it as a keyboard's text does.
pub fn text(text: &str) {
    for ch in text.chars() {
        let s: crate::keyboard::SmolStr = ch.to_string().into();
        for pressed in [true, false] {
            send(WindowEvent::KeyboardInput {
                device_id: DEVICE_ID,
                event: KeyEvent {
                    physical_key: PhysicalKey::Unidentified(NativeKeyCode::Unidentified),
                    logical_key: Key::Character(s.clone()),
                    text: if pressed { Some(s.clone()) } else { None },
                    location: KeyLocation::Standard,
                    state: if pressed { ElementState::Pressed } else { ElementState::Released },
                    repeat: false,
                    platform_specific: KeyEventExtra {},
                },
                is_synthetic: false,
            });
        }
    }
}

/// A mouse button pressed or released.
pub fn mouse_button(button: MouseButton, pressed: bool) {
    send(WindowEvent::MouseInput {
        device_id: DEVICE_ID,
        state: if pressed { ElementState::Pressed } else { ElementState::Released },
        button,
    });
}

/// The pointer at (x, y), in the window's physical pixels (menus).
pub fn cursor(x: f64, y: f64) {
    send(WindowEvent::CursorMoved { device_id: DEVICE_ID, position: PhysicalPosition::new(x, y) });
}

/// Lines scrolled (the hotbar, lists).
pub fn scroll(x: f32, y: f32) {
    send(WindowEvent::MouseWheel {
        device_id: DEVICE_ID,
        delta: MouseScrollDelta::LineDelta(x, y),
        phase: TouchPhase::Moved,
    });
}

/// Raw mouse movement (looking around while the pointer is captured).
pub fn mouse_motion(dx: f64, dy: f64) {
    let Some(mtm) = MainThreadMarker::new() else { return };
    app_state::handle_nonuser_events(
        mtm,
        std::iter::once(EventWrapper::StaticEvent(Event::DeviceEvent {
            device_id: DEVICE_ID,
            event: DeviceEvent::MouseMotion { delta: (dx, dy) },
        })),
    );
}
