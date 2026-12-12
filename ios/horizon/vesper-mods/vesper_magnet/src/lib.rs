//! Item Magnet (Vesper for iOS): walking precisely onto every drop is fiddly with a touch stick.
//! Four times a second, items and experience within reach move to each player. An item a player
//! threw isn't pulled back to them.
use std::sync::atomic::{AtomicU64, Ordering};

use mod_api::{Hooks, HostSide, PlayerTickPostEvent, ServerHost, ServerTickEvent};

/// How far the magnet reaches, in blocks.
const RANGE: u32 = 6;

/// A UUID as the four signed ints of an `[I; ...]` NBT array.
pub fn uuid_ints(uuid: u128) -> [i32; 4] {
    [(uuid >> 96) as u32 as i32, (uuid >> 64) as u32 as i32, (uuid >> 32) as u32 as i32, uuid as u32 as i32]
}

#[derive(Default)]
struct Mod {
    /// Server ticks so far, for the beat.
    ticks: AtomicU64,
}

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn server_tick(&self, _host: &mut dyn ServerHost, _event: &mut ServerTickEvent<'_>) {
        self.ticks.fetch_add(1, Ordering::Relaxed);
    }

    fn player_tick_post(&self, host: HostSide<'_>, event: &mut PlayerTickPostEvent) {
        let HostSide::Server(host) = host else { return };
        let player = event.player;
        let reader: &dyn mod_api::Host = &*host;
        if player.is_spectator(reader) != Some(false) {
            return;
        }
        let Some(profile) = player.profile(reader) else { return };
        // Each player on their own beat, four times a second.
        let beat = profile.uuid as u64 % 5;
        if (self.ticks.load(Ordering::Relaxed) + beat) % 5 != 0 {
            return;
        }
        let range = RANGE;
        let [a, b, c, d] = uuid_ints(profile.uuid);
        let thrower = format!("nbt=!{{Thrower:[I;{a},{b},{c},{d}]}}");
        let commands = host.commands();
        commands.run_command(&format!(
            "execute as {} at @s run tp @e[type=item,distance=0.5..{range},{thrower}] @s", profile.name
        ));
        commands.run_command(&format!(
            "execute as {} at @s run tp @e[type=experience_orb,distance=0.5..{range}] @s", profile.name
        ));
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn uuid_as_ints() {
        assert_eq!(super::uuid_ints(0x0000_0001_0000_0002_ffff_ffff_0000_0003), [1, 2, -1, 3]);
    }
}
