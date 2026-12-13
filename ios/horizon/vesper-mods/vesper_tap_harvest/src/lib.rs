//! Tap to Harvest (Vesper for iOS): on a touch screen a tap is "use". Tapping a grown crop drops what
//! breaking it would and plants it again at age 0, on the next server tick.
use std::sync::Mutex;

use mod_api::{Flow, GameMode, Hooks, HostSide, InteractionResult, RightClickBlockEvent, ServerHost, ServerTickEvent};

/// Crops this mod harvests: id, grown age, and a property to keep when replanting.
const CROPS: &[(&str, u32, Option<&str>)] = &[
    ("minecraft:wheat", 7, None),
    ("minecraft:carrots", 7, None),
    ("minecraft:potatoes", 7, None),
    ("minecraft:beetroots", 3, None),
    ("minecraft:nether_wart", 3, None),
    ("minecraft:cocoa", 2, Some("facing")),
];

/// The block state to plant back, if `block` is a grown crop.
pub fn replant(block: &str, prop: &dyn Fn(&str) -> Option<String>) -> Option<String> {
    let &(id, grown, keep) = CROPS.iter().find(|c| c.0 == block)?;
    if prop("age")?.parse::<u32>().ok()? < grown {
        return None;
    }
    Some(match keep {
        Some(key) => format!("{id}[age=0,{key}={}]", prop(key)?),
        None => format!("{id}[age=0]"),
    })
}

#[derive(Default)]
struct Mod {
    /// (dimension, position, state to plant) for the next tick.
    queue: Mutex<Vec<(String, [i32; 3], String)>>,
}

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn right_click_block(&self, host: HostSide<'_>, event: &mut RightClickBlockEvent<'_>) -> Flow {
        let HostSide::Server(host) = host else { return Flow::Continue };
        let click = event.click;
        let Some(player) = host.player(click.player) else { return Flow::Continue };
        let reader: &dyn mod_api::Host = &*host;
        if !matches!(player.game_mode(reader), Some(GameMode::Survival | GameMode::Creative))
            || player.is_secondary_use_active(reader) == Some(true)
        {
            return Flow::Continue;
        }
        let dimension = click.dimension.key().id();
        let Some(level) = host.level(dimension) else { return Flow::Continue };
        let pos = click.pos;
        let Some(block) = level.block(reader, pos).map(|k| k.id(reader)) else { return Flow::Continue };
        let Some(state) = replant(&block, &|key: &str| level.block_property(reader, pos, key)) else {
            return Flow::Continue;
        };
        let mut queue = self.queue.lock().unwrap_or_else(|e| e.into_inner());
        if !queue.iter().any(|(d, p, _)| *p == pos && d == dimension) {
            queue.push((dimension.to_string(), pos, state));
        }
        *event.cancellation_result = InteractionResult::Success;
        Flow::Cancel
    }

    fn server_tick(&self, host: &mut dyn ServerHost, _event: &mut ServerTickEvent<'_>) {
        let due = std::mem::take(&mut *self.queue.lock().unwrap_or_else(|e| e.into_inner()));
        for (dimension, [x, y, z], state) in due {
            // Break it as a player's hand would (its drops), then plant it again.
            if host.commands().run_command(&format!("execute in {dimension} run setblock {x} {y} {z} air destroy")) {
                host.commands().run_command(&format!("execute in {dimension} run setblock {x} {y} {z} {state}"));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::replant;
    #[test]
    fn only_grown_crops() {
        let grown = |k: &str| (k == "age").then(|| "7".to_string());
        let young = |k: &str| (k == "age").then(|| "3".to_string());
        assert_eq!(replant("minecraft:wheat", &grown).as_deref(), Some("minecraft:wheat[age=0]"));
        assert_eq!(replant("minecraft:wheat", &young), None);
        assert_eq!(replant("minecraft:stone", &grown), None);
    }
}
