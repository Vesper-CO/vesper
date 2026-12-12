//! Hotbar Refill (Vesper for iOS): the inventory is the fiddliest screen on a phone. When the held
//! stack runs out, the same item from the main inventory moves into that hotbar slot.
use std::collections::HashMap;
use std::sync::Mutex;

use mod_api::{GameMode, Hooks, HostSide, PlayerTickPostEvent};

/// What a player held last tick: (hotbar slot, item id, count).
type Held = (usize, String, u32);

/// The main inventory slot (9 to 35) to refill from: the first with `item`.
pub fn refill_from(slots: &[(u32, String)], item: &str) -> Option<u32> {
    slots.iter().filter(|(slot, id)| (9..36).contains(slot) && id == item).map(|(slot, _)| *slot).min()
}

#[derive(Default)]
struct Mod {
    held: Mutex<HashMap<u128, Held>>,
}

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn player_tick_post(&self, host: HostSide<'_>, event: &mut PlayerTickPostEvent) {
        let HostSide::Server(host) = host else { return };
        let player = event.player;
        let reader: &dyn mod_api::Host = &*host;
        if player.game_mode(reader) != Some(GameMode::Survival) {
            return;
        }
        let (Some(profile), Some(selected), Some(slots)) =
            (player.profile(reader), player.selected_slot(reader), player.inventory_slots(reader))
        else {
            return;
        };
        let slots: Vec<(u32, String, u32)> = slots
            .iter()
            .filter(|(_, s)| s.count() > 0)
            .map(|(slot, s)| (*slot, s.item().id(reader), s.count()))
            .collect();
        let now = slots.iter().find(|(slot, ..)| *slot as usize == selected);
        let mut held = self.held.lock().unwrap_or_else(|e| e.into_inner());
        let before = held.get(&profile.uuid).cloned();
        match now {
            Some((_, id, count)) => {
                held.insert(profile.uuid, (selected, id.clone(), *count));
            }
            None => {
                held.remove(&profile.uuid);
                // The same slot, emptied from a last one or two: used up, not moved away.
                let Some((slot, item, count)) = before else { return };
                if slot != selected || count > 2 {
                    return;
                }
                let ids: Vec<(u32, String)> = slots.iter().map(|(s, id, _)| (*s, id.clone())).collect();
                let Some(from) = refill_from(&ids, &item) else { return };
                let name = profile.name.clone();
                drop(held);
                let commands = host.commands();
                let inv = from - 9;
                if commands.run_command(&format!("item replace entity {name} hotbar.{slot} from entity {name} inventory.{inv}")) {
                    commands.run_command(&format!("item replace entity {name} inventory.{inv} with minecraft:air"));
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn first_matching_main_slot() {
        let slots = vec![(3, "minecraft:dirt".to_string()), (20, "minecraft:dirt".to_string()), (12, "minecraft:dirt".to_string()), (14, "minecraft:stone".to_string())];
        assert_eq!(super::refill_from(&slots, "minecraft:dirt"), Some(12));
        assert_eq!(super::refill_from(&slots, "minecraft:sand"), None);
    }
}
