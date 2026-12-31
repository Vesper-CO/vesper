"""Vesper's Hitboxes mod (vesper-mods/vesper_hitboxes) draws without the F3 menu, which phones don't have."""

ENTRIES = 'crates/horizon-client/src/debug_entries.rs'


def apply(edit, rep):
    # Its renderer is only there while the mod is on. Reduced debug info still hides it, as it hides F3+B.
    edit(ENTRIES, lambda s: rep(
        s,
        '            } else if self.enabled(&id, overlay, reduced) && !active.contains(&id) {\n',
        '            } else if (self.enabled(&id, overlay, reduced)\n'
        '                || !reduced && id == "vesper_hitboxes:boxes")\n'
        '                && !active.contains(&id)\n'
        '            {\n'))
