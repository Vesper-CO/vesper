//! Keep Inventory (Vesper for iOS): turns on the keepInventory game rule in each world as it opens.
//! Turning the mod off leaves the rule as the world has it.
use mod_api::{Hooks, ServerHost, ServerStartedEvent};

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn server_started(&self, host: &mut dyn ServerHost, _event: &mut ServerStartedEvent) {
        // The rule's name changed to snake case in 1.21.11; try both.
        let commands = host.commands();
        if !commands.run_command("gamerule keep_inventory true") {
            commands.run_command("gamerule keepInventory true");
        }
    }
}
