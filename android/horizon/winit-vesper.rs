//! Vesper: input from Vesper's on-screen controls (android/app, Controls.java), delivered to the
//! game as the keyboard and mouse events a desktop sends. prepare.py copies this file into winit's
//! Android backend as `platform_impl/android/vesper.rs`; it is public as
//! `winit::platform::android::vesper`.
//!
//! The controls call in on Android's UI thread, while the game's event loop runs on the
//! `android_main` thread: what they send waits in a queue here, the loop is woken for it, and it
//! hands the events to the game with its own (prepare.py patches `single_iteration`).

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Mutex;

use android_activity::{AndroidApp, AndroidAppWaker};

use super::{DeviceId, KeyEventExtra};
use crate::dpi::PhysicalPosition;
use crate::event::{
    DeviceEvent, ElementState, KeyEvent, MouseButton, MouseScrollDelta, TouchPhase, WindowEvent,
};
use crate::keyboard::{
    Key, KeyCode, KeyLocation, ModifiersState, NamedKey, NativeKey, NativeKeyCode, PhysicalKey,
};

/// What the controls sent, kept in plain data until the loop turns it into winit's events.
enum Input {
    Key(KeyCode, bool),
    Char(char),
    Button(MouseButton, bool),
    Cursor(f64, f64),
    Scroll(f32, f32),
    Motion(f64, f64),
}

/// An event for the loop to hand to the game.
pub(crate) enum Out {
    Window(WindowEvent),
    Device(DeviceEvent),
}

static APP: Mutex<Option<AndroidApp>> = Mutex::new(None);
static WAKER: Mutex<Option<AndroidAppWaker>> = Mutex::new(None);
static QUEUE: Mutex<VecDeque<Input>> = Mutex::new(VecDeque::new());
static WAITING: AtomicBool = AtomicBool::new(false);
static CAPTURED: AtomicBool = AtomicBool::new(false);
static OVERLAY_FOCUS: AtomicBool = AtomicBool::new(false);
static IME_ALLOWED: AtomicBool = AtomicBool::new(false);
// Shift and Control held by the controls (Sneak, sprint), as a keyboard's modifiers.
static MODIFIERS: AtomicU32 = AtomicU32::new(0);
static IME_AREA: Mutex<Option<[f64; 4]>> = Mutex::new(None);

/// The app `android_main` was given: every event loop the game makes uses it (Horizon makes its
/// loops with `EventLoop::new()`, which names none).
pub fn set_app(app: AndroidApp) {
    *WAKER.lock().unwrap() = Some(app.create_waker());
    *APP.lock().unwrap() = Some(app);
}

pub(crate) fn app() -> Option<AndroidApp> {
    APP.lock().unwrap().clone()
}

fn push(input: Input) {
    QUEUE.lock().unwrap().push_back(input);
    WAITING.store(true, Ordering::Release);
    if let Some(waker) = WAKER.lock().unwrap().as_ref() {
        waker.wake();
    }
}

/// Whether the controls sent something the loop hasn't handed on yet.
pub(crate) fn pending() -> bool {
    WAITING.load(Ordering::Acquire)
}

/// Everything the controls sent since the last call, as winit's events.
pub(crate) fn take() -> Vec<Out> {
    let inputs: Vec<Input> = {
        let mut queue = QUEUE.lock().unwrap();
        WAITING.store(false, Ordering::Release);
        queue.drain(..).collect()
    };
    let device_id = || crate::event::DeviceId(DeviceId::dummy());
    let mut out = Vec::with_capacity(inputs.len());
    for input in inputs {
        let event = match input {
            Input::Key(code, pressed) => {
                let (logical_key, text) = logical(code);
                let location = match code {
                    KeyCode::ShiftLeft | KeyCode::ControlLeft => KeyLocation::Left,
                    _ => KeyLocation::Standard,
                };
                out.push(Out::Window(WindowEvent::KeyboardInput {
                    device_id: device_id(),
                    event: KeyEvent {
                        physical_key: PhysicalKey::Code(code),
                        logical_key,
                        text: if pressed { text.map(Into::into) } else { None },
                        location,
                        state: state(pressed),
                        repeat: false,
                        platform_specific: KeyEventExtra {},
                    },
                    is_synthetic: false,
                }));
                // A keyboard also reports Shift and Control as modifiers. Horizon lets sneak and
                // sprint go when the modifiers say Shift or Control is up, so the Sneak button and
                // the stick's sprint report them too.
                let bit = match code {
                    KeyCode::ShiftLeft => ModifiersState::SHIFT,
                    KeyCode::ControlLeft => ModifiersState::CONTROL,
                    _ => continue,
                };
                let mut held = ModifiersState::from_bits_truncate(MODIFIERS.load(Ordering::Relaxed));
                held.set(bit, pressed);
                MODIFIERS.store(held.bits(), Ordering::Relaxed);
                Out::Window(WindowEvent::ModifiersChanged(held.into()))
            },
            Input::Char(ch) => {
                // Pressed and released, as one character from a keyboard.
                let s: smol_str::SmolStr = ch.to_string().into();
                for pressed in [true, false] {
                    out.push(Out::Window(WindowEvent::KeyboardInput {
                        device_id: device_id(),
                        event: KeyEvent {
                            physical_key: PhysicalKey::Unidentified(NativeKeyCode::Unidentified),
                            logical_key: Key::Character(s.clone()),
                            text: if pressed { Some(s.clone()) } else { None },
                            location: KeyLocation::Standard,
                            state: state(pressed),
                            repeat: false,
                            platform_specific: KeyEventExtra {},
                        },
                        is_synthetic: false,
                    }));
                }
                continue;
            },
            Input::Button(button, pressed) => Out::Window(WindowEvent::MouseInput {
                device_id: device_id(),
                state: state(pressed),
                button,
            }),
            Input::Cursor(x, y) => Out::Window(WindowEvent::CursorMoved {
                device_id: device_id(),
                position: PhysicalPosition::new(x, y),
            }),
            Input::Scroll(x, y) => Out::Window(WindowEvent::MouseWheel {
                device_id: device_id(),
                delta: MouseScrollDelta::LineDelta(x, y),
                phase: TouchPhase::Moved,
            }),
            Input::Motion(dx, dy) => Out::Device(DeviceEvent::MouseMotion { delta: (dx, dy) }),
        };
        out.push(event);
    }
    out
}

fn state(pressed: bool) -> ElementState {
    if pressed {
        ElementState::Pressed
    } else {
        ElementState::Released
    }
}

fn logical(code: KeyCode) -> (Key, Option<&'static str>) {
    let letter = |s: &'static str| (Key::Character(s.into()), Some(s));
    match code {
        KeyCode::KeyA => letter("a"),
        KeyCode::KeyC => letter("c"),
        KeyCode::KeyD => letter("d"),
        KeyCode::KeyE => letter("e"),
        KeyCode::KeyQ => letter("q"),
        KeyCode::KeyS => letter("s"),
        KeyCode::KeyT => letter("t"),
        KeyCode::KeyW => letter("w"),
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
        KeyCode::Space => (Key::Named(NamedKey::Space), Some(" ")),
        KeyCode::ShiftLeft => (Key::Named(NamedKey::Shift), None),
        KeyCode::ControlLeft => (Key::Named(NamedKey::Control), None),
        KeyCode::Escape => (Key::Named(NamedKey::Escape), None),
        KeyCode::Enter => (Key::Named(NamedKey::Enter), Some("\r")),
        KeyCode::Tab => (Key::Named(NamedKey::Tab), None),
        KeyCode::Backspace => (Key::Named(NamedKey::Backspace), None),
        KeyCode::F1 => (Key::Named(NamedKey::F1), None),
        KeyCode::F3 => (Key::Named(NamedKey::F3), None),
        KeyCode::F5 => (Key::Named(NamedKey::F5), None),
        // Custom buttons in the touch controls (TouchLayout.Keys).
        KeyCode::KeyB => letter("b"),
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
        KeyCode::KeyR => letter("r"),
        KeyCode::KeyU => letter("u"),
        KeyCode::KeyV => letter("v"),
        KeyCode::KeyX => letter("x"),
        KeyCode::KeyY => letter("y"),
        KeyCode::KeyZ => letter("z"),
        KeyCode::Digit0 => letter("0"),
        KeyCode::Minus => letter("-"),
        KeyCode::Equal => letter("="),
        KeyCode::Comma => letter(","),
        KeyCode::Period => letter("."),
        KeyCode::Semicolon => letter(";"),
        KeyCode::BracketLeft => letter("["),
        KeyCode::BracketRight => letter("]"),
        KeyCode::Backquote => letter("`"),
        KeyCode::Quote => letter("'"),
        KeyCode::Backslash => letter("\\"),
        KeyCode::Delete => (Key::Named(NamedKey::Delete), None),
        KeyCode::Insert => (Key::Named(NamedKey::Insert), None),
        KeyCode::Home => (Key::Named(NamedKey::Home), None),
        KeyCode::End => (Key::Named(NamedKey::End), None),
        KeyCode::PageUp => (Key::Named(NamedKey::PageUp), None),
        KeyCode::PageDown => (Key::Named(NamedKey::PageDown), None),
        KeyCode::CapsLock => (Key::Named(NamedKey::CapsLock), None),
        KeyCode::F2 => (Key::Named(NamedKey::F2), None),
        KeyCode::F4 => (Key::Named(NamedKey::F4), None),
        KeyCode::F6 => (Key::Named(NamedKey::F6), None),
        KeyCode::F7 => (Key::Named(NamedKey::F7), None),
        KeyCode::F8 => (Key::Named(NamedKey::F8), None),
        KeyCode::F9 => (Key::Named(NamedKey::F9), None),
        KeyCode::F10 => (Key::Named(NamedKey::F10), None),
        KeyCode::F11 => (Key::Named(NamedKey::F11), None),
        KeyCode::F12 => (Key::Named(NamedKey::F12), None),
        KeyCode::ArrowUp => (Key::Named(NamedKey::ArrowUp), None),
        KeyCode::ArrowDown => (Key::Named(NamedKey::ArrowDown), None),
        KeyCode::ArrowLeft => (Key::Named(NamedKey::ArrowLeft), None),
        KeyCode::ArrowRight => (Key::Named(NamedKey::ArrowRight), None),
        KeyCode::AltLeft => (Key::Named(NamedKey::Alt), None),
        _ => (Key::Unidentified(NativeKey::Unidentified), None),
    }
}

/// A key pressed or released, as on a hardware keyboard.
pub fn key(code: KeyCode, pressed: bool) {
    push(Input::Key(code, pressed));
}

/// Typed text, one key press and release per character, carrying it as a keyboard's text does.
pub fn text(text: &str) {
    for ch in text.chars() {
        push(Input::Char(ch));
    }
}

/// A mouse button pressed or released.
pub fn mouse_button(button: MouseButton, pressed: bool) {
    push(Input::Button(button, pressed));
}

/// The pointer at (x, y), in the window's physical pixels (menus).
pub fn cursor(x: f64, y: f64) {
    push(Input::Cursor(x, y));
}

/// Lines scrolled (the hotbar, lists).
pub fn scroll(x: f32, y: f32) {
    push(Input::Scroll(x, y));
}

/// Raw mouse movement (looking around while the pointer is captured).
pub fn mouse_motion(dx: f64, dy: f64) {
    push(Input::Motion(dx, dy));
}

/// The controls' window takes the focus for the keyboard (true) or gives it back (false). Meanwhile
/// the game window's focus loss isn't passed on.
pub fn overlay_focus(focused: bool) {
    OVERLAY_FOCUS.store(focused, Ordering::Relaxed);
}

pub(crate) fn overlay_focused() -> bool {
    OVERLAY_FOCUS.load(Ordering::Relaxed)
}

/// The game grabbed the pointer (playing) or let it go (a menu).
pub(crate) fn set_captured(captured: bool) {
    CAPTURED.store(captured, Ordering::Relaxed);
}

/// Whether the game holds the pointer: the controls play, else they point and click.
pub fn captured() -> bool {
    CAPTURED.load(Ordering::Relaxed)
}

/// The game wants text (a text box has focus) or no longer does (Window::set_ime_allowed).
pub(crate) fn set_ime_allowed(allowed: bool) {
    if allowed != IME_ALLOWED.swap(allowed, Ordering::Relaxed) {
        *IME_AREA.lock().unwrap() = None;
    }
}

/// Where the focused text box is, in the window's physical pixels (Window::set_ime_cursor_area).
pub(crate) fn set_ime_area(x: f64, y: f64, width: f64, height: f64) {
    *IME_AREA.lock().unwrap() = Some([x, y, width, height]);
}

/// Whether a text box has focus.
pub fn ime_allowed() -> bool {
    IME_ALLOWED.load(Ordering::Relaxed)
}

/// The focused text box, in physical pixels (x, y, width, height), when the game said where.
pub fn ime_area() -> Option<[f64; 4]> {
    if ime_allowed() {
        *IME_AREA.lock().unwrap()
    } else {
        None
    }
}
