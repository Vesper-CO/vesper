//! What the crosshair is on, set by Horizon each client tick (prepare.py patches
//! horizon-client's client_tick_steps) and read by Vesper's touch controls (vesper-horizon),
//! so a tap hits a mob and uses or places on a block. Safe code only: horizon-client forbids
//! `unsafe`.
#![forbid(unsafe_code)]

use std::sync::atomic::{AtomicU8, Ordering};

/// Nothing under the crosshair.
pub const NOTHING: u8 = 0;
/// A block.
pub const BLOCK: u8 = 1;
/// An entity (a mob, a player, an item frame…).
pub const ENTITY: u8 = 2;

static TARGET: AtomicU8 = AtomicU8::new(NOTHING);

/// Records what the crosshair is on.
pub fn set(kind: u8) {
    TARGET.store(kind, Ordering::Relaxed);
}

/// What the crosshair was on at the last client tick.
pub fn get() -> u8 {
    TARGET.load(Ordering::Relaxed)
}
