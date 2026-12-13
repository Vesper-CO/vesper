//! Performance (Vesper for iOS): frames a second and the slowest frame of the last second, so a
//! player can see whether a lower render distance or Battery Saver's cap helps on their phone.
use std::sync::Mutex;
use std::time::{Duration, Instant};

use mod_api::{ClientHost, Corner, Hooks, Registrar, RegistrationContext, RenderFramePostEvent, RenderGuiPostEvent, SettingSpec};

#[derive(Default)]
struct Window {
    start: Option<Instant>,
    last: Option<Instant>,
    frames: u32,
    slowest: Duration,
    /// What the HUD shows: the last full second's frame rate and slowest frame in ms.
    shown: Option<(u32, u32)>,
}

static STATS: Mutex<Window> = Mutex::new(Window { start: None, last: None, frames: 0, slowest: Duration::ZERO, shown: None });

/// The colour for a frame rate: green from 50, yellow from 28, red below.
pub fn color(fps: u32) -> u32 {
    match fps {
        50.. => 0xFF8CF08C,
        28.. => 0xFFFFD84A,
        _ => 0xFFFF7A7A,
    }
}

impl Window {
    fn frame(&mut self, now: Instant) {
        if let Some(last) = self.last {
            self.slowest = self.slowest.max(now - last);
        }
        self.last = Some(now);
        let start = *self.start.get_or_insert(now);
        self.frames += 1;
        let span = now - start;
        if span >= Duration::from_secs(1) {
            let fps = (f64::from(self.frames) / span.as_secs_f64()).round() as u32;
            self.shown = Some((fps, self.slowest.as_millis() as u32));
            self.start = Some(now);
            self.frames = 0;
            self.slowest = Duration::ZERO;
        }
    }
}

#[derive(Default)]
struct Mod;

#[mod_api::horizon_mod]
impl Hooks for Mod {
    fn register(&self, r: &mut dyn Registrar, _cx: &RegistrationContext) {
        let _ = r.register_setting(SettingSpec::toggle("slowest", "Show the slowest frame", true));
    }

    fn render_frame_post(&self, _host: &mut dyn ClientHost, _event: &mut RenderFramePostEvent) {
        if let Ok(mut s) = STATS.lock() {
            s.frame(Instant::now());
        }
    }

    fn render_gui_post(&self, host: &dyn ClientHost, event: &mut RenderGuiPostEvent<'_>) {
        let Some((fps, slowest)) = STATS.lock().ok().and_then(|s| s.shown) else { return };
        let mut line = format!("{fps} FPS");
        if host.setting_bool("slowest").unwrap_or(true) {
            line.push_str(&format!("  slowest {slowest} ms"));
        }
        let draw = &mut *event.draw;
        let w = draw.text_width(&line) + 6.0;
        let (bx, by) = event.corners.place(Corner::TopLeft, w, 13.0);
        draw.fill([bx, by, w, 13.0], 0x78000000);
        draw.text(&line, [bx + 3.0, by + 2.0], color(fps), true);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_a_second() {
        let mut w = Window::default();
        let t = Instant::now();
        for i in 0..=60u64 {
            w.frame(t + Duration::from_micros(i * 16_667));
        }
        let (fps, slowest) = w.shown.unwrap();
        assert!((59..=61).contains(&fps), "{fps}");
        assert!(slowest <= 17);
    }

    #[test]
    fn colours() {
        assert_eq!(color(60), 0xFF8CF08C);
        assert_eq!(color(30), 0xFFFFD84A);
        assert_eq!(color(12), 0xFFFF7A7A);
    }
}
