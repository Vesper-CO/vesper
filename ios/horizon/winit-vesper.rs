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
        _ => (Key::Unidentified(NativeKey::Unidentified), None),
    }
}

/// A key pressed or released, as on a hardware keyboard.
pub fn key(code: KeyCode, pressed: bool) {
    let (logical_key, text) = logical(code);
    let location = match code {
        KeyCode::ShiftLeft | KeyCode::ControlLeft => KeyLocation::Left,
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
    // A keyboard also reports Shift and Control as modifiers. Horizon lets sneak and sprint go
    // when the modifiers say Shift or Control is up, so the Sneak button must report them too.
    let bit = match code {
        KeyCode::ShiftLeft => ModifiersState::SHIFT,
        KeyCode::ControlLeft => ModifiersState::CONTROL,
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
