//! What Vesper for Android's app and Horizon tell each other, in safe code (horizon-client forbids
//! `unsafe`):
//! - the game's command line: an Android app's library has none, so the app hands the game its
//!   arguments (vesper-horizon-android) and Horizon's entry reads them here (prepare.py);
//! - what the crosshair is on, set by Horizon each client tick (prepare.py patches
//!   client_tick_steps) and read by the touch controls, so a tap hits a mob and uses or places on
//!   a block;
//! - a game controller's state and its comings and goings (Gamepad.java, through
//!   vesper-horizon-android), which Horizon reads as its hardware pad (prepare.py patches pad/mod.rs).
#![forbid(unsafe_code)]

use std::ffi::OsString;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};

// The hotbar's place and Key Binds waiting for a key, the same on iPhone and Android.
mod place;
pub use place::{hotbar_move, key_wanted, set_hotbar_place, set_key_wanted};

static ARGS: OnceLock<Vec<OsString>> = OnceLock::new();

/// The game's arguments, without the program name. Only the first call counts.
pub fn set_args(args: Vec<OsString>) {
    let _ = ARGS.set(args);
}

/// The arguments the app gave the game (none if it gave none).
pub fn args() -> Vec<OsString> {
    ARGS.get().cloned().unwrap_or_default()
}

/// Nothing under the crosshair.
pub const NOTHING: u8 = 0;
/// A block.
pub const BLOCK: u8 = 1;
/// An entity (a mob, a player, an item frame…).
pub const ENTITY: u8 = 2;

static TARGET: AtomicU8 = AtomicU8::new(NOTHING);

/// Records what the crosshair is on.
pub fn set_target(kind: u8) {
    TARGET.store(kind, Ordering::Relaxed);
}

/// What the crosshair was on at the last client tick.
pub fn target() -> u8 {
    TARGET.load(Ordering::Relaxed)
}

static HOLD_USES: AtomicBool = AtomicBool::new(false);

/// Records whether the item in hand is one to hold down to use now: food the player can eat, a drink, a bow, a shield...
pub fn set_hold_uses(uses: bool) {
    HOLD_USES.store(uses, Ordering::Relaxed);
}

/// Whether holding the screen should use the item in hand (else it breaks), as of the last client tick.
pub fn hold_uses() -> bool {
    HOLD_USES.load(Ordering::Relaxed)
}

// A game controller on the phone (Android's key and motion events, Gamepad.java), for Horizon's own
// controller support: the Android build has Horizon's controller handling (bindings, the menu cursor,
// the radial menu) but no reader of its own, so the pad's state comes in here and prepare.py has
// Horizon read it as its hardware pad. The same as Vesper for iOS (vesper-target).

/// A pad's inputs: buttons as Horizon's `Button` bits (South 0, East 1, West 2, North 3, LB 4, RB 5,
/// Select 8, Start 9, LS 10, RS 11, Up 12, Down 13, Left 14, Right 15), sticks `[x, y]` with right
/// and up positive, triggers 0 to 1.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Pad {
    pub buttons: u32,
    pub left: [f32; 2],
    pub right: [f32; 2],
    pub triggers: [f32; 2],
}

/// A controller came (its glyph family: 0 unknown, 1 Xbox, 2 PlayStation, 3 Nintendo) or went.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PadChange {
    Connected(u8),
    Disconnected,
}

static PAD: std::sync::Mutex<Pad> = std::sync::Mutex::new(Pad {
    buttons: 0,
    left: [0.0; 2],
    right: [0.0; 2],
    triggers: [0.0; 2],
});
static PAD_CHANGES: std::sync::Mutex<Vec<PadChange>> = std::sync::Mutex::new(Vec::new());

/// The controller's state now (all at rest when none is connected).
pub fn set_pad(pad: Pad) {
    *PAD.lock().unwrap_or_else(|e| e.into_inner()) = pad;
}

pub fn pad() -> Pad {
    *PAD.lock().unwrap_or_else(|e| e.into_inner())
}

/// Records a controller coming or going, for the game's notice.
pub fn pad_changed(change: PadChange) {
    let mut changes = PAD_CHANGES.lock().unwrap_or_else(|e| e.into_inner());
    if changes.len() < 16 {
        changes.push(change);
    }
}

/// The comings and goings since the last call.
pub fn take_pad_changes() -> Vec<PadChange> {
    std::mem::take(&mut *PAD_CHANGES.lock().unwrap_or_else(|e| e.into_inner()))
}
