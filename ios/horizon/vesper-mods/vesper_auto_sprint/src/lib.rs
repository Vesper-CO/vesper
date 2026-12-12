//! Auto Sprint (Vesper for iOS): on a touch stick, holding sprint means pushing past the edge the
//! whole time. This sprints whenever the player walks forward and isn't sneaking. The game still
//! decides whether they may (hunger, blindness, using an item).
use mod_api::{ClientHost, Hooks, MovementInputEvent, Registrar, RegistrationContext, SettingSpec};

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let _ = r.register_setting(SettingSpec::toggle("enabled", "Sprint when walking forward", true));
    }

    fn movement_input(&self, host: &dyn ClientHost, event: &mut MovementInputEvent) {
        // Leaving `sprint` as it came keeps the sprint key (the stick's edge) working.
        if event.forward > 0.5 && !event.sneak && host.setting_bool("enabled").unwrap_or(true) {
            event.sprint = true;
        }
    }
}
