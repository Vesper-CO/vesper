//! Zoom (Vesper for iOS): pinch the game with two fingers to zoom. Vesper's touch controls hold the
//! zoom key (C) while two fingers pinch, and turn the pinch into scroll steps: the same input as a
//! keyboard and mouse, where you hold C and scroll to zoom further. Horizon eases the view like the
//! spyglass's (the `zoom` hook).
use std::sync::atomic::{AtomicU32, Ordering};

use mod_api::{ClientHost, Flow, Hooks, KeyRegistration, MouseScrollingEvent, Registrar, RegistrationContext, SettingSpec, Zoom, ZoomEvent};

const ID: &str = "vesper_zoom";
const KEY: &str = "zoom";
/// The zoom the setting starts at, as a multiple of the normal view.
const START: [f32; 4] = [2.0, 3.0, 4.0, 6.0];
/// The least and most zoom; one scroll step (or pinch step) multiplies or divides by `STEP`.
pub const MIN: f32 = 1.5;
pub const MAX: f32 = 50.0;
pub const STEP: f32 = 1.25;

/// The zoom while the key is held, as f32 bits; 0 before the first scroll since it went down.
static NOW: AtomicU32 = AtomicU32::new(0);

/// `zoom` moved `steps` steps (positive zooms in), kept within the range.
pub fn after_steps(zoom: f32, steps: i32) -> f32 {
    (zoom * STEP.powi(steps)).clamp(MIN, MAX)
}

/// Mouse or finger turning while zoomed: the view turns as far across the screen as it does unzoomed.
pub fn turn_for(zoom: f32, slower: bool) -> f32 {
    if slower { (1.0 / zoom).clamp(0.02, 1.0) } else { 1.0 }
}

fn start(host: &dyn ClientHost) -> f32 {
    let pick = host.setting_choice("start").unwrap_or(2) as usize;
    START.get(pick).copied().unwrap_or(4.0)
}

fn current(host: &dyn ClientHost) -> f32 {
    match NOW.load(Ordering::Relaxed) {
        0 => start(host),
        bits => f32::from_bits(bits),
    }
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        r.register_key_mapping(KeyRegistration::new(KEY, "key.keyboard.c").label(&format!("{ID}.key.{KEY}")));
        let labels: Vec<String> = START.iter().map(|v| format!("{v}×")).collect();
        let _ = r.register_setting(SettingSpec::choice("start", "Zoom to", labels, 2));
        let _ = r.register_setting(SettingSpec::toggle("smooth", "Ease in and out", true));
        let _ = r.register_setting(SettingSpec::toggle("slower", "Turn slower while zoomed", true));
    }

    fn zoom(&self, host: &dyn ClientHost, _event: &mut ZoomEvent) -> Option<Zoom> {
        if !host.is_down(ID, KEY) {
            NOW.store(0, Ordering::Relaxed);
            return None;
        }
        let factor = current(host);
        Some(Zoom {
            factor,
            smooth: host.setting_bool("smooth").unwrap_or(true),
            turn: turn_for(factor, host.setting_bool("slower").unwrap_or(true)),
        })
    }

    /// Scrolling (or pinching) while zoomed zooms further instead of changing the hotbar slot.
    fn mouse_scrolling(&self, host: &mut dyn ClientHost, event: &mut MouseScrollingEvent) -> Flow {
        let steps = event.accumulated[1];
        if steps == 0 || !host.is_down(ID, KEY) {
            return Flow::Continue;
        }
        let zoom = after_steps(current(&*host), steps);
        NOW.store(zoom.to_bits(), Ordering::Relaxed);
        Flow::Cancel
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn steps_stay_in_range() {
        assert_eq!(after_steps(4.0, 1), 5.0);
        assert_eq!(after_steps(4.0, -100), MIN);
        assert_eq!(after_steps(40.0, 5), MAX);
    }

    #[test]
    fn turning_follows_the_zoom() {
        assert_eq!(turn_for(4.0, true), 0.25);
        assert_eq!(turn_for(4.0, false), 1.0);
    }
}
