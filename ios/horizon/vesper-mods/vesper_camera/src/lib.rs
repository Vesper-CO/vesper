//! Camera (Vesper for iOS): the View button cycles first person, third person behind and third
//! person in front. Most players never want the front one, so it can be skipped, and the
//! third-person camera can sit closer or further than the game's 4 blocks.
use mod_api::{CameraDistanceEvent, CameraType, CameraTypeCycleEvent, ClientHost, Hooks, Registrar, RegistrationContext, SettingSpec};

/// The distances the setting offers, in blocks; the game's is 4.
pub const DISTANCES: [f32; 6] = [2.0, 3.0, 4.0, 6.0, 8.0, 12.0];
const NORMAL: u32 = 2;

/// The view after `next` when the front view is skipped.
pub fn after(next: CameraType, skip_front: bool) -> CameraType {
    if skip_front && next == CameraType::ThirdPersonFront { CameraType::FirstPerson } else { next }
}

/// The game's distance (4 blocks, scaled by the player's size and mount) moved to `wanted` at that scale.
pub fn scaled(vanilla: f32, wanted: f32) -> f32 {
    vanilla / 4.0 * wanted
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let _ = r.register_setting(SettingSpec::toggle("skip_front", "Skip the front view", true));
        let labels: Vec<String> = DISTANCES
            .iter()
            .enumerate()
            .map(|(i, d)| if i as u32 == NORMAL { format!("{d} blocks (normal)") } else { format!("{d} blocks") })
            .collect();
        let _ = r.register_setting(SettingSpec::choice("distance", "Third-person distance", labels, NORMAL as usize));
    }

    fn camera_type_cycle(&self, host: &mut dyn ClientHost, event: &mut CameraTypeCycleEvent<'_>) {
        *event.next = after(*event.next, host.setting_bool("skip_front").unwrap_or(true));
    }

    fn camera_distance(&self, host: &dyn ClientHost, event: &mut CameraDistanceEvent<'_>) {
        let pick = host.setting_choice("distance").unwrap_or(NORMAL);
        if pick == NORMAL {
            return;
        }
        if let Some(&wanted) = DISTANCES.get(pick as usize) {
            event.distance = scaled(event.distance, wanted);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn skips_the_front_view() {
        assert_eq!(after(CameraType::ThirdPersonFront, true), CameraType::FirstPerson);
        assert_eq!(after(CameraType::ThirdPersonFront, false), CameraType::ThirdPersonFront);
        assert_eq!(after(CameraType::ThirdPersonBack, true), CameraType::ThirdPersonBack);
    }

    #[test]
    fn keeps_the_scale() {
        assert_eq!(scaled(4.0, 8.0), 8.0);
        assert_eq!(scaled(2.0, 8.0), 4.0); // a baby-sized player
    }
}
