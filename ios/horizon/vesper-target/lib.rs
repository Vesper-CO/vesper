//! What the crosshair is on, set by Horizon each client tick (prepare.py patches
//! horizon-client's client_tick_steps) and read by Vesper's touch controls (vesper-horizon),
//! so a tap hits a mob and uses or places on a block. Safe code only: horizon-client forbids
//! `unsafe`.
#![forbid(unsafe_code)]

use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};

// The hotbar's place and Key Binds waiting for a key, the same on iPhone and Android.
mod place;
pub use place::{hotbar_move, key_wanted, set_hotbar_place, set_key_wanted};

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

static HOLD_USES: AtomicBool = AtomicBool::new(false);

/// Records whether the item in hand is one to hold down to use now: food the player can eat, a drink, a bow, a shield...
pub fn set_hold_uses(uses: bool) {
    HOLD_USES.store(uses, Ordering::Relaxed);
}

/// Whether holding the screen should use the item in hand (else it breaks), as of the last client tick.
pub fn hold_uses() -> bool {
    HOLD_USES.load(Ordering::Relaxed)
}

// The hotbar, for Vesper's hotbar slot buttons: the selected slot and which slots hold something,
// set by Horizon each client tick, read by the buttons (they light up, and show their number when
// empty).
static HOTBAR: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);

/// Records the selected slot (0 to 8) and the filled slots (bit i for slot i).
pub fn set_hotbar(selected: u8, filled: u16) {
    HOTBAR.store(u32::from(selected) << 16 | u32::from(filled), Ordering::Relaxed);
}

/// The selected slot and the filled slots' bits, as of the last client tick.
pub fn hotbar() -> (u8, u16) {
    let v = HOTBAR.load(Ordering::Relaxed);
    ((v >> 16) as u8, v as u16)
}

/// One hotbar slot button: the slot (0 to 8), its centre and its width and height, as fractions
/// of the screen. The game draws the slot's item in it (prepare.py patches the hotbar's drawing).
pub type SlotButton = [f32; 5];

static SLOT_BUTTONS: std::sync::Mutex<Vec<SlotButton>> = std::sync::Mutex::new(Vec::new());

/// The slot buttons on the screen now (none while a menu is open or the editor shows).
pub fn set_slot_buttons(buttons: Vec<SlotButton>) {
    *SLOT_BUTTONS.lock().unwrap_or_else(|e| e.into_inner()) = buttons;
}

pub fn slot_buttons() -> Vec<SlotButton> {
    SLOT_BUTTONS.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

static OPEN_FOLDER: std::sync::OnceLock<fn(&std::path::Path)> = std::sync::OnceLock::new();

/// Sets what shows a folder in the Files app (vesper-horizon, once at the start).
pub fn on_open_folder(open: fn(&std::path::Path)) {
    let _ = OPEN_FOLDER.set(open);
}

/// Shows a folder in the Files app, for the game's Open Pack Folder buttons.
pub fn open_folder(path: &std::path::Path) {
    if let Some(open) = OPEN_FOLDER.get() {
        open(path);
    }
}

// Studio's free camera, for Vesper's touch controls: while it flies with the pointer free, the
// controls show the stick and turn the view by dragging, and taps on Studio's top bar and timeline
// still click. Set by Horizon each client tick.
static STUDIO: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
static STUDIO_TOP: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);
static STUDIO_BOTTOM: std::sync::atomic::AtomicU32 = std::sync::atomic::AtomicU32::new(0);

/// Studio flags: the free camera flies.
pub const STUDIO_FLYING: u8 = 1;
/// Studio flags: a top bar menu is open (it takes taps below the bar too).
pub const STUDIO_MENU: u8 = 2;

/// Records Studio's flags and the fractions of the screen its top bar and its timeline cover.
pub fn set_studio(flags: u8, top: f32, bottom: f32) {
    STUDIO.store(u32::from(flags), Ordering::Relaxed);
    STUDIO_TOP.store(top.to_bits(), Ordering::Relaxed);
    STUDIO_BOTTOM.store(bottom.to_bits(), Ordering::Relaxed);
}

/// Studio's flags, top bar and timeline fractions as of the last client tick.
pub fn studio() -> (u8, f32, f32) {
    (
        STUDIO.load(Ordering::Relaxed) as u8,
        f32::from_bits(STUDIO_TOP.load(Ordering::Relaxed)),
        f32::from_bits(STUDIO_BOTTOM.load(Ordering::Relaxed)),
    )
}

// A game controller on the iPhone or iPad (Apple's GameController, VesperGamepad.m), for Horizon's own
// controller support: the iOS build has Horizon's controller handling (bindings, the menu cursor, the
// radial menu) but no reader of its own, so the pad's state comes in here and prepare.py has Horizon
// read it as its hardware pad.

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
