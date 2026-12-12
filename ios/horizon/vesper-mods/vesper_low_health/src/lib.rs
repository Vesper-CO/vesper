//! Low Health Warning (Vesper for iOS): the hearts are small on a phone. At three hearts or fewer,
//! a pulsing red glow around the screen's edges.
use std::sync::atomic::{AtomicU32, Ordering};

use mod_api::client::hud_layout::GuiDraw;
use mod_api::{ClientHost, HealthHudEvent, Hooks, Registrar, RegistrationContext, RenderGuiPostEvent, SettingSpec};

const LEVELS: [f32; 3] = [4.0, 6.0, 8.0];

/// The health the HUD last drew, as f32 bits (0: none yet).
static HEALTH: AtomicU32 = AtomicU32::new(0);
static MILLIS: AtomicU32 = AtomicU32::new(0);

/// The glow's strength (0 to 1) at `health` out of a `level` threshold, `millis` into a pulse.
pub fn glow(health: f32, level: f32, millis: u32) -> f32 {
    if health <= 0.0 || health > level {
        return 0.0;
    }
    let pulse = 0.5 + 0.5 * ((millis % 1200) as f32 / 1200.0 * std::f32::consts::TAU).sin();
    let depth = 1.0 - (health - 1.0).max(0.0) / level;
    (0.35 + 0.65 * depth) * (0.55 + 0.45 * pulse)
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let labels = vec!["2 hearts".to_string(), "3 hearts".to_string(), "4 hearts".to_string()];
        let _ = r.register_setting(SettingSpec::choice("level", "Warn at", labels, 1));
    }

    fn health_hud(&self, _host: &mut dyn ClientHost, event: &mut HealthHudEvent<'_>) -> Option<Vec<GuiDraw>> {
        HEALTH.store(event.inputs.health.to_bits(), Ordering::Relaxed);
        MILLIS.store(event.inputs.millis as u32, Ordering::Relaxed);
        None // Horizon draws the hearts as always
    }

    fn render_gui_post(&self, host: &dyn ClientHost, event: &mut RenderGuiPostEvent<'_>) {
        let level = LEVELS.get(host.setting_choice("level").unwrap_or(1) as usize).copied().unwrap_or(6.0);
        let strength = glow(f32::from_bits(HEALTH.load(Ordering::Relaxed)), level, MILLIS.load(Ordering::Relaxed));
        if strength <= 0.0 {
            return;
        }
        let draw = &mut *event.draw;
        let [w, h] = draw.size();
        let red = |a: f32| ((a.clamp(0.0, 1.0) * 255.0) as u32) << 24 | 0x00C8_1010;
        let edge = (w.min(h) * 0.12).max(12.0);
        // Top and bottom bands fade inwards; the sides as steps of a fading fill.
        draw.fill_gradient([0.0, 0.0, w, edge], red(0.7 * strength), red(0.0));
        draw.fill_gradient([0.0, h - edge, w, edge], red(0.0), red(0.7 * strength));
        let steps = 8;
        for i in 0..steps {
            let a = 0.7 * strength * (1.0 - i as f32 / steps as f32) / steps as f32 * 2.0;
            let x = i as f32 * edge / steps as f32;
            draw.fill([x, 0.0, edge / steps as f32, h], red(a));
            draw.fill([w - x - edge / steps as f32, 0.0, edge / steps as f32, h], red(a));
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn only_when_low() {
        assert_eq!(super::glow(20.0, 6.0, 0), 0.0);
        assert_eq!(super::glow(0.0, 6.0, 0), 0.0);
        assert!(super::glow(3.0, 6.0, 300) > 0.0);
    }
}
