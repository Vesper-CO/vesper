//! Step Up (Vesper for iOS): sets the player's step height to a full block, so walking into a
//! one-block step climbs it, as a slab or stair does. Set again on every join and respawn.
use mod_api::{Hooks, PlayerLoggedInEvent, PlayerRespawnedEvent, ServerHost};

fn step_up(host: &mut dyn ServerHost, name: &str) {
    host.commands().run_command(&format!("attribute {name} minecraft:step_height base set 1.0"));
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn player_logged_in(&self, host: &mut dyn ServerHost, event: &mut PlayerLoggedInEvent<'_>) {
        step_up(host, event.name);
    }

    fn player_respawned(&self, host: &mut dyn ServerHost, event: &mut PlayerRespawnedEvent<'_>) {
        step_up(host, event.name);
    }
}
