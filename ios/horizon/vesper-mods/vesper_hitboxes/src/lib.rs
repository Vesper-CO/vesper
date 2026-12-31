//! Hitboxes (Vesper for iOS): a box around other players, red once they're close enough to hit.
//!
//! The game hands over the boxes its own F3+B view draws, so invisible players aren't in them. The
//! lines are hidden behind blocks, and a server that asks for reduced debug info gets no boxes.
use mod_api::{
    ClientHost, DebugEntry, DebugGroup, DebugRenderer, DebugRendererViewEvent, Hooks,
    RegisterDebugEntriesEvent, RegisterDebugRenderersEvent, Registrar, RegistrationContext, SettingSpec, WorldDepth,
    WorldLine,
};

/// phone_hitboxes.py keeps this renderer on whenever the mod is: phones have no F3 menu to switch it.
const RENDERER: &str = "vesper_hitboxes:boxes";
const IN_REACH: u32 = 0xFFFF_2020;
const TOO_FAR: u32 = 0xFFFF_FFFF;
const WIDTH: f32 = 2.5;
/// Survival's reach, if the game doesn't say.
const REACH: f64 = 3.0;

/// How far `eye` is from the nearest point of a box: 0 inside it.
fn distance(eye: [f64; 3], [low, high]: [[f64; 3]; 2]) -> f64 {
    (0..3).map(|i| (low[i] - eye[i]).max(eye[i] - high[i]).max(0.0).powi(2)).sum::<f64>().sqrt()
}

/// The twelve edges of a box.
fn edges([low, high]: [[f64; 3]; 2]) -> [[[f64; 3]; 2]; 12] {
    let corner = |bits: usize| std::array::from_fn(|i| if bits >> i & 1 == 1 { high[i] } else { low[i] });
    let mut out = [[[0.0; 3]; 2]; 12];
    let mut n = 0;
    for axis in 0..3 {
        for bits in (0..8).filter(|bits| bits >> axis & 1 == 0) {
            out[n] = [corner(bits), corner(bits | 1 << axis)];
            n += 1;
        }
    }
    out
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let labels = vec!["Players".to_string(), "Players and mobs".to_string()];
        let _ = r.register_setting(SettingSpec::choice("show", "Show boxes on", labels, 0));
    }

    fn register_debug_entries(&self, _cx: &RegistrationContext, event: &mut RegisterDebugEntriesEvent<'_>) {
        event.entries.push(DebugEntry { id: RENDERER.to_string(), group: DebugGroup::Renderer });
    }

    fn register_debug_renderers(&self, _cx: &RegistrationContext, event: &mut RegisterDebugRenderersEvent<'_>) {
        event.renderers.push(DebugRenderer { id: RENDERER.to_string() });
    }

    fn debug_renderer_view(&self, host: &dyn ClientHost, event: &mut DebugRendererViewEvent<'_>) {
        if event.id != RENDERER {
            return;
        }
        let Some(me) = host.local_player().map(|p| p.entity()) else { return };
        let mobs = host.setting_choice("show").unwrap_or(0) == 1;
        // In first person the camera is the eye; otherwise the player's own box is in the list.
        let own = event.entities.iter().find(|e| e.entity == Some(me)).and_then(|e| e.eye);
        let eye = own.unwrap_or(event.view.camera);
        let reach = host
            .living(me)
            .and_then(|living| host.living_attribute_value(living, "minecraft:entity_interaction_range"))
            .unwrap_or(REACH);
        let mut lines = Vec::new();
        for e in event.entities {
            let player = e.kind.is_some_and(|kind| kind.id(host) == "minecraft:player");
            if e.entity == Some(me) || !e.living || !(player || mobs) {
                continue;
            }
            let color = if distance(eye, e.bounds) <= reach { IN_REACH } else { TOO_FAR };
            lines.extend(edges(e.bounds).map(|[from, to]| WorldLine::new(from, to, color, WIDTH, WorldDepth::Tested)));
        }
        // A crowd can be more than one view holds: the boxes that fit are drawn.
        for some in lines.chunks(12) {
            if event.draw.lines(some).is_err() {
                break;
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const BOX: [[f64; 3]; 2] = [[2.0, 0.0, -0.3], [2.6, 1.8, 0.3]];

    #[test]
    fn distance_is_to_the_nearest_point() {
        assert_eq!(distance([0.0, 1.6, 0.0], BOX), 2.0);
        assert_eq!(distance([2.3, 1.0, 0.0], BOX), 0.0);
        assert!((distance([-1.0, 5.8, 0.0], BOX) - 5.0).abs() < 1e-9);
    }

    #[test]
    fn a_box_has_twelve_different_edges() {
        let all = edges(BOX);
        for (i, [from, to]) in all.iter().enumerate() {
            assert_eq!((0..3).filter(|&a| from[a] != to[a]).count(), 1);
            assert!(all[..i].iter().all(|e| e != &[*from, *to]));
        }
    }
}
