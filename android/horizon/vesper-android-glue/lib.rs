//! What Vesper for Android's app and Horizon tell each other, in safe code (horizon-client forbids
//! `unsafe`):
//! - the game's command line: an Android app's library has none, so the app hands the game its
//!   arguments (vesper-horizon-android) and Horizon's entry reads them here (prepare.py);
//! - what the crosshair is on, set by Horizon each client tick (prepare.py patches
//!   client_tick_steps) and read by the touch controls, so a tap hits a mob and uses or places on
//!   a block.
#![forbid(unsafe_code)]

use std::ffi::OsString;
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU8, Ordering};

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
