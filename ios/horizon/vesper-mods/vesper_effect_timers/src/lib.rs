//! Effect Timers (Vesper for iOS): the game shows effect icons but not how long they last until you
//! open the inventory. This lists each effect with its level and time left, under the other boxes
//! in the top left corner: green for good effects, red for bad ones, yellow in their last 10 seconds.
use mod_api::{ClientHost, Corner, EffectCategory, Hooks, Registrar, RegistrationContext, RenderGuiPostEvent, SettingSpec};

/// `ticks` (20 a second; -1 is endless) as m:ss, or h:mm:ss past an hour.
pub fn time_left(ticks: i32) -> String {
    if ticks < 0 {
        return "∞".to_string();
    }
    let s = ticks / 20;
    if s >= 3600 { format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60) } else { format!("{}:{:02}", s / 60, s % 60) }
}

/// The level after the name: nothing for I, then II to X, then the number.
pub fn level(amplifier: i32) -> String {
    const ROMAN: [&str; 10] = ["", " II", " III", " IV", " V", " VI", " VII", " VIII", " IX", " X"];
    match ROMAN.get(amplifier.max(0) as usize) {
        Some(r) => r.to_string(),
        None => format!(" {}", amplifier + 1),
    }
}

/// "minecraft:night_vision" → "Night vision", when the game has no name for it.
fn fallback(id: &str) -> String {
    let path = id.rsplit(':').next().unwrap_or(id).replace('_', " ");
    let mut c = path.chars();
    c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let _ = r.register_setting(SettingSpec::toggle("beacon", "Include beacon and conduit effects", true));
    }

    fn render_gui_post(&self, host: &dyn ClientHost, event: &mut RenderGuiPostEvent<'_>) {
        let Some(player) = host.local_player() else { return };
        let Some(living) = host.living(player.entity()) else { return };
        let Some(mut effects) = living.effects(host) else { return };
        let beacon = host.setting_bool("beacon").unwrap_or(true);
        effects.retain(|e| e.visible && (beacon || !e.ambient));
        if effects.is_empty() {
            return;
        }
        // Endless ones last, then the soonest to run out first.
        effects.sort_by_key(|e| if e.duration < 0 { i32::MAX } else { e.duration });
        let lines: Vec<(String, u32)> = effects
            .iter()
            .map(|e| {
                let id = e.id.id(host);
                let (ns, path) = id.split_once(':').unwrap_or(("minecraft", id.as_str()));
                let name = host.translate(&format!("effect.{ns}.{path}")).unwrap_or_else(|| fallback(&id));
                let color = if (0..200).contains(&e.duration) {
                    0xFFFFD84A
                } else {
                    match e.id.category(host) {
                        Some(EffectCategory::Harmful) => 0xFFFF7A7A,
                        Some(EffectCategory::Beneficial) => 0xFF8CF08C,
                        _ => 0xFFFFFFFF,
                    }
                };
                (format!("{}{}  {}", name, level(e.amplifier), time_left(e.duration)), color)
            })
            .collect();
        let draw = &mut *event.draw;
        let w = lines.iter().map(|(l, _)| draw.text_width(l)).fold(0.0, f32::max) + 6.0;
        let h = lines.len() as f32 * 10.0 + 3.0;
        let (bx, by) = event.corners.place(Corner::TopLeft, w, h);
        draw.fill([bx, by, w, h], 0x78000000);
        for (i, (line, color)) in lines.iter().enumerate() {
            draw.text(line, [bx + 3.0, by + 2.0 + i as f32 * 10.0], *color, true);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn times() {
        assert_eq!(time_left(-1), "∞");
        assert_eq!(time_left(20 * 75), "1:15");
        assert_eq!(time_left(20 * 3725), "1:02:05");
    }

    #[test]
    fn levels() {
        assert_eq!(level(0), "");
        assert_eq!(level(1), " II");
        assert_eq!(level(254), " 255");
        assert_eq!(fallback("minecraft:night_vision"), "Night vision");
    }
}
