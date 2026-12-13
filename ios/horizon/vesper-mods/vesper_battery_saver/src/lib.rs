//! Battery Saver (Vesper for iOS): a phone has no fan. Menus don't need 60 frames a second, a game
//! in the background needs almost none, and a cap on play saves a lot of battery on older phones.
use mod_api::{ClientHost, FramerateLimitEvent, Hooks, Registrar, RegistrationContext, SettingSpec};

/// The frame rates the menu setting offers.
const MENU_FPS: [i32; 3] = [30, 45, 60];

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let labels: Vec<String> = MENU_FPS.iter().map(|v| format!("{v} FPS")).collect();
        let _ = r.register_setting(SettingSpec::choice("menu_fps", "Frame rate in menus", labels, 0));
        let _ = r.register_setting(SettingSpec::toggle("play_30", "Cap play at 30 FPS", false));
    }

    fn framerate_limit(&self, host: &dyn ClientHost, event: &mut FramerateLimitEvent) {
        let cap = if !event.focused || event.minimized {
            5
        } else if !event.in_world {
            let pick = host.setting_choice("menu_fps").unwrap_or(0) as usize;
            MENU_FPS.get(pick).copied().unwrap_or(30)
        } else if host.setting_bool("play_30").unwrap_or(false) {
            30
        } else {
            return;
        };
        event.limit = event.limit.min(cap);
    }
}
