//! What the voice chat and the phone's app tell each other: Vesper's touch controls look here a few
//! times a second and call in from the app's own thread, so it is all atomics and never waits for
//! the voice chat.
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering::Relaxed};

/// The bits of [`state`].
pub const HERE: u32 = 1; // the server has voice chat: show the buttons
pub const TALK: u32 = 2; // the microphone is on (the Talk button is lit)
pub const MIC: u32 = 4; // the microphone is wanted: ask the player for it
pub const TYPING: u32 = 8; // a text box of the menu has the focus: show the keyboard

/// Whether the phone lets the game use the microphone, as the app says.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Allowed {
    /// Not asked yet, or not answered.
    Unknown,
    Yes,
    No,
}

static HERE_NOW: AtomicBool = AtomicBool::new(false);
static TALK_NOW: AtomicBool = AtomicBool::new(false);
static MIC_NOW: AtomicBool = AtomicBool::new(false);
static TYPING_NOW: AtomicBool = AtomicBool::new(false);
static ALLOWED: AtomicU8 = AtomicU8::new(0);
/// What the Talk button asks: 1 on, 2 off, 0 nothing new.
static ASKED_TALK: AtomicU8 = AtomicU8::new(0);
static ASKED_MENU: AtomicBool = AtomicBool::new(false);

// ---------- for the app ----------

pub fn state() -> u32 {
    let bit = |on: &AtomicBool, bit| if on.load(Relaxed) { bit } else { 0 };
    bit(&HERE_NOW, HERE) | bit(&TALK_NOW, TALK) | bit(&MIC_NOW, MIC) | bit(&TYPING_NOW, TYPING)
}

/// The player's answer about the microphone: 1 yes, 2 no, else not known.
pub fn set_allowed(answer: u8) {
    ALLOWED.store(if answer <= 2 { answer } else { 0 }, Relaxed);
}

/// The Talk button: the microphone on or off.
pub fn talk(on: bool) {
    ASKED_TALK.store(if on { 1 } else { 2 }, Relaxed);
}

/// The Voice button: opens the menu.
pub fn menu() {
    ASKED_MENU.store(true, Relaxed);
}

// ---------- for the voice chat ----------

pub(crate) fn allowed() -> Allowed {
    match ALLOWED.load(Relaxed) {
        1 => Allowed::Yes,
        2 => Allowed::No,
        _ => Allowed::Unknown,
    }
}

pub(crate) fn want_mic(on: bool) {
    MIC_NOW.store(on, Relaxed);
}

pub(crate) fn show(here: bool, talk: bool, typing: bool) {
    HERE_NOW.store(here, Relaxed);
    TALK_NOW.store(talk, Relaxed);
    TYPING_NOW.store(typing, Relaxed);
}

pub(crate) fn asked_talk() -> Option<bool> {
    match ASKED_TALK.swap(0, Relaxed) {
        1 => Some(true),
        2 => Some(false),
        _ => None,
    }
}

/// Whether the Voice button was tapped (once).
pub fn asked_menu() -> bool {
    ASKED_MENU.swap(false, Relaxed)
}
