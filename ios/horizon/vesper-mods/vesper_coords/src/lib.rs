//! Coordinates (Vesper for iOS): F3 needs a keyboard. A small box in the top left corner shows the
//! block you stand on and the way you face.
use mod_api::{ClientHost, Corner, Hooks, Registrar, RegistrationContext, RenderGuiPostEvent, SettingSpec};

/// The way a yaw faces (Minecraft's: 0 is south, 90 west).
pub fn facing(yaw: f32) -> &'static str {
    const NAMES: [&str; 8] = ["South", "Southwest", "West", "Northwest", "North", "Northeast", "East", "Southeast"];
    let i = (yaw.rem_euclid(360.0) / 45.0).round() as usize % 8;
    NAMES[i]
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let _ = r.register_setting(SettingSpec::toggle("facing", "Show the way you face", true));
    }

    fn render_gui_post(&self, host: &dyn ClientHost, event: &mut RenderGuiPostEvent<'_>) {
        let Some(camera) = host.camera() else { return };
        let [x, y, z] = camera.position;
        let feet = y - f64::from(camera.eye_height);
        let mut lines = vec![format!("{} {} {}", x.floor() as i64, feet.floor() as i64, z.floor() as i64)];
        if host.setting_bool("facing").unwrap_or(true) {
            lines.push(facing(camera.yaw).to_string());
        }
        let draw = &mut *event.draw;
        let w = lines.iter().map(|l| draw.text_width(l)).fold(0.0, f32::max) + 6.0;
        let h = lines.len() as f32 * 10.0 + 3.0;
        let (bx, by) = event.corners.place(Corner::TopLeft, w, h);
        draw.fill([bx, by, w, h], 0x78000000);
        for (i, line) in lines.iter().enumerate() {
            draw.text(line, [bx + 3.0, by + 2.0 + i as f32 * 10.0], 0xFFFFFFFF, true);
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn faces() {
        assert_eq!(super::facing(0.0), "South");
        assert_eq!(super::facing(90.0), "West");
        assert_eq!(super::facing(-90.0), "East");
        assert_eq!(super::facing(179.0), "North");
    }
}
