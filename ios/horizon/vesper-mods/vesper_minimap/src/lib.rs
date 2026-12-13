//! Minimap (Vesper for iOS): asks Horizon for its own minimap (the `minimap` hook), sized for a
//! phone screen. Horizon draws it; this mod only says where and how big.
use mod_api::{ClientHost, Corner, Hooks, Minimap, MinimapEvent, Registrar, RegistrationContext, SettingSpec};

/// Side length in GUI pixels: small, medium, large.
pub const SIZES: [f32; 3] = [56.0, 72.0, 96.0];
/// Blocks per map pixel: close, normal, far.
pub const RANGES: [f32; 3] = [0.5, 1.0, 2.0];
pub const CORNERS: [Corner; 2] = [Corner::TopRight, Corner::TopLeft];

fn pick<T: Copy>(host: &dyn ClientHost, key: &str, from: &[T], default: u32) -> T {
    let i = host.setting_choice(key).unwrap_or(default) as usize;
    *from.get(i).unwrap_or(&from[default as usize])
}

fn names(list: &[&str]) -> Vec<String> {
    list.iter().map(|s| s.to_string()).collect()
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let _ = r.register_setting(SettingSpec::choice("size", "Size", names(&["Small", "Medium", "Large"]), 1));
        let _ = r.register_setting(SettingSpec::choice("range", "How much it shows", names(&["Close by", "Normal", "Far"]), 1));
        let _ = r.register_setting(SettingSpec::choice("corner", "Corner", names(&["Top right", "Top left"]), 0));
        let _ = r.register_setting(SettingSpec::toggle("round", "Round", true));
        let _ = r.register_setting(SettingSpec::toggle("rotate", "Turn with you (off: north is up)", false));
    }

    fn minimap(&self, host: &dyn ClientHost, _event: &mut MinimapEvent) -> Option<Minimap> {
        Some(Minimap {
            corner: pick(host, "corner", &CORNERS, 0),
            size: pick(host, "size", &SIZES, 1),
            blocks_per_pixel: pick(host, "range", &RANGES, 1),
            rotate: host.setting_bool("rotate").unwrap_or(false),
            round: host.setting_bool("round").unwrap_or(true),
        })
    }
}
