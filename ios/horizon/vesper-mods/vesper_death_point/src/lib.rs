//! Death Point (Vesper for iOS): after a death, a chat line with where it happened, kept in chat to
//! look back at on the way there.
use mod_api::{Hooks, PlayerRespawnedEvent, ServerHost, Text};

#[derive(Default)]
struct Mod;

/// "the Nether" for minecraft:the_nether, and so on.
pub fn dimension_name(id: &str) -> String {
    match id {
        "minecraft:overworld" => "the Overworld".into(),
        "minecraft:the_nether" => "the Nether".into(),
        "minecraft:the_end" => "the End".into(),
        other => other.to_string(),
    }
}

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn player_respawned(&self, host: &mut dyn ServerHost, event: &mut PlayerRespawnedEvent<'_>) {
        let Some(player) = host.player(event.player) else { return };
        let Some(at) = player.last_death_location(&*host) else { return };
        let p = at.pos();
        let line = format!("You died at {} {} {} in {}.", p.x, p.y, p.z, dimension_name(&at.dimension().to_string()));
        let _ = player.tell(host, Text::literal(line));
    }
}
