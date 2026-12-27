"""Shader pack fixes for both phone builds (ios/horizon and android/horizon prepare.py)."""


def apply(edit, rep):
    # The key that turns the shader pack on and off (K) waits for the next key or click once its row is
    # tapped. On a phone that's the next tap, a left click, so from then on every attack turned the pack
    # off. A tap can't be this key: it's neither bound nor read, which also fixes games where it was saved.
    edit('crates/horizon-client-render/src/options_ui.rs', lambda s: rep(s, """        if name == pages::PAGE_KEY {
            return self.bind_page_key(value);
        }
""", """        if name == pages::PAGE_KEY {
            return self.bind_page_key(value);
        }
        // Vesper: a tap is a click, and would turn the pack off at every attack.
        if name == crate::extras::SHADER_PACK_KEY && value.starts_with("key.mouse.") {
            return Vec::new();
        }
"""))
    edit('crates/horizon-client/src/game/interface/shader_pack_toggle.rs', lambda s: rep(s, """            || name == "key.keyboard.unknown"
        {
            return false;
        }
        let dir""", """            || name == "key.keyboard.unknown"
            || name.starts_with("key.mouse.")
        {
            return false;
        }
        let dir"""))

    # A pack that reads normal and specular maps (Mellow) loads them with a full resource reload, and
    # turning it off dropped them with another, in the middle of the world: the iPhone game froze there.
    # The maps stay loaded until the game closes instead, which also makes turning it on again quick.
    edit('crates/horizon-client/src/game/interface/shader_packs.rs', lambda s: rep(rep(s, """            if horizon_client::sprites::labpbr_maps()
                && self.rest_loader.is_none()""", """            // Vesper: phones keep the maps.
            if !cfg!(any(target_os = "ios", target_os = "android"))
                && horizon_client::sprites::labpbr_maps()
                && self.rest_loader.is_none()"""), """            if material_maps != horizon_client::sprites::labpbr_maps() {
""", """            if material_maps != horizon_client::sprites::labpbr_maps()
                && (material_maps || !cfg!(any(target_os = "ios", target_os = "android")))
            {
"""))
    edit('crates/horizon-client/src/game/modding/native_shaders.rs', lambda s: rep(s, """        if material_maps != horizon_client::sprites::labpbr_maps() {
            if let""", """        if material_maps != horizon_client::sprites::labpbr_maps()
            && (material_maps || !cfg!(any(target_os = "ios", target_os = "android")))
        {
            if let"""))
