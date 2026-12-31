"""The hotbar where the player put it, and keys assigned from the touch buttons, for both phone builds
(ios/horizon and android/horizon prepare.py)."""


def apply(edit, rep, glue, system):
    """glue: the crate the touch controls and the game share (place.rs); system: its target_os."""
    here = '#[cfg(target_os = "%s")]' % system
    game = 'crates/horizon-client/src/game/'

    # The hotbar, then what goes with it (hearts, food, experience, the held item's name, the action bar), scaled
    # and moved to the place the controls editor gave it. The hotbar's own is done inside its layer: the slot
    # buttons' items, drawn after it there, have places of their own.
    edit(game + 'interface/hud.rs', lambda s: s if 'vesper_move_hotbar' in s else rep(rep(rep(s,
        '''            self.gui_layer("minecraft:hotbar", batch, |g, batch| {
                if spectator {
                    g.draw_spectator_hotbar(batch);
''', '''            self.gui_layer("minecraft:hotbar", batch, |g, batch| {
                %s
                let vesper_from = batch.vertices.len();
                if spectator {
                    g.draw_spectator_hotbar(batch);
                    %s
                    vesper_move_hotbar(batch, vesper_from, false);
''' % (here, here)),
        '''                    g.hotbar_items = items;
''', '''                    g.hotbar_items = items;
                    %s
                    vesper_move_hotbar(batch, vesper_from, false);
''' % here),
        '''impl Game<'_> {
''', '''/// Vesper: what the hotbar's layers drew since `from`, moved to where the player put the hotbar.
%s
pub(in crate::game) fn vesper_move_hotbar(batch: &mut HudBatch, from: usize, rows: bool) {
    let Some([k, dx, dy]) = %s::hotbar_move([batch.width, batch.height], rows) else {
        return;
    };
    for v in batch.vertices.iter_mut().skip(from) {
        v.pos = [v.pos[0] * k + dx, v.pos[1] * k + dy];
    }
}

impl Game<'_> {
''' % (here, glue)))
    edit(game + 'native_hooks/shared.rs', lambda s: rep(s,
        '''        let drawn = (!canceled).then(|| draw(self, batch));
        let vertices = batch.vertices.get(start..).unwrap_or_default();
''', '''        let drawn = (!canceled).then(|| draw(self, batch));
        // Vesper: these go with the hotbar.
        %s
        if matches!(
            layer,
            "minecraft:player_health"
                | "minecraft:vehicle_health"
                | "minecraft:contextual_info_bar"
                | "minecraft:selected_item_name"
                | "minecraft:spectator_tooltip"
                | "minecraft:overlay_message"
        ) {
            crate::game::hud::vesper_move_hotbar(batch, start, true);
        }
        let vertices = batch.vertices.get(start..).unwrap_or_default();
''' % here))

    # Key Binds waiting for a key: the touch controls show their buttons, which are away in a menu, to press one.
    edit(game + 'interface/pad/mod.rs', lambda s: rep(s,
        '''        self.ui.options.pad_glyphs = Glyphs::of(&self.settings.controller, self.pad.style);
''', '''        // Vesper: the touch controls show their buttons while a key is waited for.
        %s
        %s::set_key_wanted(self.ui.options.selected_key.is_some());
        self.ui.options.pad_glyphs = Glyphs::of(&self.settings.controller, self.pad.style);
''' % (here, glue)))
    edit(game + 'interface/startup_menu.rs', lambda s: rep(s,
        '''    pub(super) fn draw_menu(&mut self, batch: &mut HudBatch) {
''', '''    pub(super) fn draw_menu(&mut self, batch: &mut HudBatch) {
        // Vesper: the touch controls show their buttons while a key is waited for.
        %s
        %s::set_key_wanted(self.menu.options_open && self.menu.options.selected_key.is_some());
''' % (here, glue)))
