//! Where the player put the hotbar with Vesper's controls editor, and whether the game waits for a
//! new key, between the phone's touch controls and Horizon (phone_hotbar.py patches the game). The
//! same file on iPhone (vesper-target) and Android (vesper-android-glue, copied by its prepare.py).

use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

/// Minecraft's hotbar in GUI pixels, and how high the rows above it (experience, hearts, armor,
/// the held item's name) reach.
const WIDTH: f32 = 182.0;
const HEIGHT: f32 = 22.0;
const ROWS: f32 = 50.0;

static PLACE: Mutex<Option<[f32; 3]>> = Mutex::new(None);

/// The hotbar's left, top and width as fractions of the screen, or `None` where the game puts it.
pub fn set_hotbar_place(place: Option<[f32; 3]>) {
    let ok = |p: &[f32; 3]| p.iter().all(|v| v.is_finite()) && p[2] > 0.0;
    *PLACE.lock().unwrap_or_else(|e| e.into_inner()) = place.filter(ok);
}

/// How the game moves what it drew for the hotbar on a `gui` sized screen: scale, then add x and y.
/// `rows` is for what goes with it (hearts, food, experience...): above the hotbar as always, or
/// under it when the hotbar is too near the top of the screen for them.
pub fn hotbar_move(gui: [f32; 2], rows: bool) -> Option<[f32; 3]> {
    let place = *PLACE.lock().unwrap_or_else(|e| e.into_inner());
    place.map(|place| moved(place, gui, rows))
}

fn moved([left, top, width]: [f32; 3], [w, h]: [f32; 2], rows: bool) -> [f32; 3] {
    let k = width * w / WIDTH;
    let (x, y) = ((w / 2.0).floor() - WIDTH / 2.0, h.floor() - HEIGHT);
    let mut dy = top * h - y * k;
    if rows && top * h < ROWS * k {
        dy += (HEIGHT + ROWS) * k;
    }
    [k, left * w - x * k, dy]
}

static KEY_WANTED: AtomicBool = AtomicBool::new(false);

/// Records whether the game's Key Binds screen waits for a key.
pub fn set_key_wanted(wanted: bool) {
    KEY_WANTED.store(wanted, Ordering::Relaxed);
}

/// Whether it does: the touch controls then show their buttons over the menu, to press one.
pub fn key_wanted() -> bool {
    KEY_WANTED.load(Ordering::Relaxed)
}

#[cfg(test)]
mod tests {
    use super::*;

    const GUI: [f32; 2] = [640.0, 360.0];

    fn at([k, dx, dy]: [f32; 3], x: f32, y: f32) -> [f32; 2] {
        [x * k + dx, y * k + dy]
    }

    fn near(a: [f32; 2], b: [f32; 2]) -> bool {
        (a[0] - b[0]).abs() < 0.01 && (a[1] - b[1]).abs() < 0.01
    }

    #[test]
    fn the_games_own_place_moves_nothing() {
        let m = moved([229.0 / 640.0, 338.0 / 360.0, 182.0 / 640.0], GUI, true);
        assert!((m[0] - 1.0).abs() < 1e-4 && near([m[1], m[2]], [0.0, 0.0]), "{m:?}");
    }

    #[test]
    fn the_hotbar_lands_on_its_place() {
        // Twice as wide, its left top corner at (100, 200).
        let m = moved([100.0 / 640.0, 200.0 / 360.0, 364.0 / 640.0], GUI, false);
        assert!(near(at(m, 229.0, 338.0), [100.0, 200.0]));
        assert!(near(at(m, 229.0 + 182.0, 360.0), [464.0, 244.0]));
        // The rows keep their distance above it.
        assert!(near(at(moved([100.0 / 640.0, 200.0 / 360.0, 364.0 / 640.0], GUI, true), 229.0, 321.0), [100.0, 166.0]));
    }

    #[test]
    fn near_the_top_the_rows_go_under_it() {
        let place = [100.0 / 640.0, 10.0 / 360.0, 182.0 / 640.0];
        assert!(near(at(moved(place, GUI, false), 229.0, 338.0), [100.0, 10.0]));
        // The highest row starts right under the hotbar.
        assert!(near(at(moved(place, GUI, true), 229.0, 338.0 - ROWS), [100.0, 32.0]));
    }

    #[test]
    fn a_broken_place_is_no_place() {
        set_hotbar_place(Some([f32::NAN, 0.0, 0.5]));
        assert_eq!(hotbar_move(GUI, false), None);
        set_hotbar_place(Some([0.1, 0.1, 0.0]));
        assert_eq!(hotbar_move(GUI, false), None);
        set_hotbar_place(Some([0.1, 0.1, 0.5]));
        assert!(hotbar_move(GUI, false).is_some());
        set_hotbar_place(None);
        assert_eq!(hotbar_move(GUI, false), None);
    }
}
