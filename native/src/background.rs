//! Vesper's night sky, drawn in Rust: the same scene as src/js/background.js (gradient sky, breathing moon, twinkling
//! stars, shooting stars, blocky hills with decorated trees and snow for Christmas). Each frame also makes a blurred,
//! more saturated copy at a quarter of the size: glass panels show their slice of it, which is what CSS
//! `backdrop-filter: blur(16px) saturate(1.3)` did in the web view.

use resvg::tiny_skia::{
    self, Color, FillRule, GradientStop, LinearGradient, Mask, Paint, PathBuilder, Pixmap, Point, RadialGradient, Rect,
    Shader, SpreadMode, Transform,
};

const DW: f32 = 1500.0;
const DH: f32 = 900.0;

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> f32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 40) as f32 / (1u64 << 24) as f32
    }
    fn range(&mut self, a: f32, b: f32) -> f32 { a + self.next() * (b - a) }
}

pub struct Star { pub x: f32, pub y: f32, pub r: f32, pub p: f32, pub s: f32, pub a: f32 }
pub struct Flake { pub x: f32, pub y: f32, pub r: f32, pub v: f32, pub p: f32, pub s: f32, pub a: f32 }
pub struct Layer { pub cols: Vec<(f32, f32)>, step: f32, color: Color, par: f32 }
struct Shoot { x: f32, y: f32, vx: f32, vy: f32, life: f32 }

pub const SKY: u8 = 1;
pub const STARS: u8 = 2;
pub const MOON: u8 = 4;
pub const HILLS: u8 = 8;
pub const CLOUDS: u8 = 16;

/// The Christmas theme (snow caps and decorated trees), switched from Settings while the app runs.
pub static XMAS: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(true);
/// Light mode: a sunny day over the same hills (src/js/background-day.js), switched from Settings.
pub static DAY: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
/// Set while the worker thread draws the sky. A theme switch then waits for the worker's first pictures in the new
/// theme and swaps colours and sky in the same frame; without it the colours change a frame or two before the sky.
pub static WORKER: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

/// The day scene's pictures (src/assets/day and src/assets/xmas), each rasterised once per size in use.
pub const RAYS: usize = 0;
pub const SUN: usize = 1;
pub const CLOUD: usize = 2; // 2, 3, 4
pub const HILL: usize = 5; // 5, 6, 7: back, middle, front
pub const XHILL: usize = 8; // 8, 9, 10: snowy
pub const TREE: usize = 11;
pub const XTREE: usize = 12;
/// Where each picture goes, in scene units: x, y, width, height.
const DAY_BOX: [(f32, f32, f32, f32); 13] = [(0., 0., 900., 900.), (0., 0., 470., 470.), (0., 0., 420., 120.), (0., 0., 300., 100.), (0., 0., 520., 140.),
    (-80., 610., 1730., 390.), (-80., 685., 1730., 315.), (-80., 765., 1730., 235.), (-80., 610., 1730., 390.), (-80., 685., 1730., 315.), (-80., 765., 1730., 235.),
    (0., 0., 120., 210.), (0., 0., 120., 210.)];
const HILL_PAR: [f32; 3] = [6.0, 12.0, 22.0];

/// A drifting cloud of the day sky: which picture, where it starts, size, speed, opacity and parallax.
pub struct Cloud { pub n: usize, pub x: f32, pub y: f32, pub w: f32, pub h: f32, pub v: f32, pub a: f32, pub par: f32 }
impl Cloud {
    /// Its left edge at time `t`: it drifts right and comes back in on the left (the same sum as in sky.slint).
    pub fn x_at(&self, t: f32) -> f32 {
        let span = DW + 200.0 + self.w;
        (self.x + self.v * t + self.w + 80.0).rem_euclid(span) - self.w - 80.0
    }
}
pub struct Fly { x: f32, y: f32, p: f32, s: f32, c: (u8, u8, u8), dir: f32 }

pub struct Scene {
    rng: Rng,
    pub hills: Pixmap,
    pub hills_y: f32, // logical pixels
    updates: u32,
    pub new_back: bool, // sharp changed in the last update
    pub new_blur: bool, // blurred changed in the last update
    pub stars: Vec<Star>,
    pub sparks: Vec<(f32, f32, f32, f32)>,
    pub snow: Vec<Flake>,
    pub layers: Vec<Layer>,
    shoot: Option<Shoot>,
    next_shoot: f32,
    tree: Vec<(Pixmap, f32)>, // one sprite per scale in use (the sharp and the small render)
    tree_svg: Option<resvg::usvg::Tree>,
    pub xmas: bool,
    pub day: bool,
    pub clouds: Vec<Cloud>,
    pub motes: Vec<Flake>,
    flies: Vec<Fly>,
    day_svg: Vec<Option<resvg::usvg::Tree>>,
    day_px: Vec<Vec<(Pixmap, f32)>>,
    pub sharp: Pixmap,
    pub blurred: Pixmap,
}

fn color(hex: u32) -> Color { Color::from_rgba8((hex >> 16) as u8, (hex >> 8) as u8, hex as u8, 255) }
fn rgba(r: u8, g: u8, b: u8, a: f32) -> Color { Color::from_rgba8(r, g, b, (a.clamp(0.0, 1.0) * 255.0) as u8) }

/// Deterministic blocky terrain, like the banner (same generator as the web version).
fn layer(base: f32, amp: f32, step: f32, seed: u64, color: Color, par: f32) -> Layer {
    let (mut h, mut s) = (base, seed);
    let mut rand = || { s = (s * 16807) % 2147483647; s as f32 / 2147483647.0 };
    let mut cols = vec![];
    let mut x = -80.0;
    while x < DW + 80.0 {
        h += ((rand() * 3.0 - 1.0).floor()) * step;
        h = h.clamp(base - amp, base + amp);
        cols.push((x, h));
        x += step * 2.0;
    }
    Layer { cols, step, color, par }
}

impl Scene {
    pub fn new(tree_svg: Option<&[u8]>, day_svg: &[&[u8]]) -> Self {
        let mut rng = Rng(0x9E3779B97F4A7C15);
        let stars = (0..170).map(|_| Star { x: rng.range(0.0, DW), y: rng.range(0.0, 620.0), r: rng.range(0.6, 2.2), p: rng.range(0.0, 6.28), s: rng.range(0.6, 2.4), a: rng.range(0.35, 1.0) }).collect();
        let sparks = [(1215.0, 215.0, 34.0), (330.0, 170.0, 20.0), (690.0, 95.0, 14.0), (120.0, 330.0, 12.0), (1380.0, 120.0, 16.0)]
            .into_iter().map(|(x, y, s)| (x, y, s, rng.range(0.0, 6.28))).collect();
        let snow = (0..150).map(|_| Flake { x: rng.range(0.0, DW), y: rng.range(0.0, DH), r: rng.range(1.3, 3.8), v: rng.range(26.0, 72.0), p: rng.range(0.0, 6.28), s: rng.range(0.4, 1.2), a: rng.range(0.6, 1.0) }).collect();
        let layers = vec![layer(690.0, 70.0, 30.0, 3, color(0x2c2370), 6.0), layer(755.0, 60.0, 30.0, 4, color(0x1f1855), 12.0), layer(820.0, 45.0, 30.0, 5, color(0x120f33), 22.0)];
        let tree_svg = tree_svg.and_then(|d| resvg::usvg::Tree::from_data(d, &resvg::usvg::Options::default()).ok());
        let next_shoot = rng.range(2.0, 5.0);
        const CL: [(f32, f32); 3] = [(420.0, 120.0), (300.0, 100.0), (520.0, 140.0)];
        let clouds = (0..7).map(|i| {
            let (w, h) = CL[i % 3];
            let sc = rng.range(0.7, 1.25);
            Cloud { n: i % 3, w: w * sc, h: h * sc, x: (i as f32 / 7.0) * (DW + 700.0) - 350.0 + rng.range(-60.0, 60.0), y: rng.range(70.0, 400.0), v: rng.range(5.0, 14.0), a: rng.range(0.8, 1.0), par: rng.range(5.0, 14.0) }
        }).collect();
        let motes = (0..26).map(|_| Flake { x: rng.range(0.0, DW), y: rng.range(120.0, 800.0), r: rng.range(1.2, 2.8), p: rng.range(0.0, 6.28), s: rng.range(0.4, 1.2), v: rng.range(4.0, 12.0), a: 1.0 }).collect();
        const WING: [(u8, u8, u8); 6] = [(255, 158, 196), (255, 209, 102), (143, 211, 255), (255, 255, 255), (195, 166, 255), (255, 143, 94)];
        let flies = (0..16).map(|i| Fly { x: rng.range(0.0, DW), y: rng.range(560.0, 830.0), p: rng.range(0.0, 6.28), s: rng.range(0.8, 2.0), c: WING[i % 6], dir: if rng.next() < 0.5 { -1.0 } else { 1.0 } }).collect();
        let day_svg: Vec<_> = day_svg.iter().map(|d| resvg::usvg::Tree::from_data(d, &resvg::usvg::Options::default()).ok()).collect();
        let day_px = day_svg.iter().map(|_| Vec::new()).collect();
        Scene { rng, stars, sparks, snow, layers, shoot: None, next_shoot, tree: Vec::new(), tree_svg, xmas: true, day: false, clouds, motes, flies, day_svg, day_px, hills: Pixmap::new(1, 1).unwrap(), hills_y: 0.0, updates: 0, new_back: false, new_blur: false, sharp: Pixmap::new(1, 1).unwrap(), blurred: Pixmap::new(1, 1).unwrap() }
    }

    pub fn ground_at(l: &Layer, x: f32) -> f32 {
        let mut g = l.cols[0].1;
        for &(cx, h) in &l.cols { if cx <= x { g = h; } }
        g
    }

    /// The decorated tree, rasterised once per size (it is a vector file).
    fn tree_sprite(&mut self, k: f32) -> Option<&Pixmap> {
        let svg = self.tree_svg.as_ref()?;
        if !self.tree.iter().any(|(_, tk)| (tk - k).abs() <= 0.01) {
            let (w, h) = ((120.0 * k).ceil() as u32, (210.0 * k).ceil() as u32);
            let mut pm = Pixmap::new(w.max(1), h.max(1))?;
            let size = svg.size();
            resvg::render(svg, Transform::from_scale(w as f32 / size.width(), h as f32 / size.height()), &mut pm.as_mut());
            if self.tree.len() >= 2 { self.tree.remove(0); }
            self.tree.push((pm, k));
        }
        self.tree.iter().find(|(_, tk)| (tk - k).abs() <= 0.01).map(|(p, _)| p)
    }

    /// Draw `parts` of the scene for a `w` x `h` pixel window (`k`: pixels per CSS pixel) into `pm`, whose top row is
    /// window row `y0`.
    fn draw(&mut self, pm: &mut Pixmap, w: u32, h: u32, k: f32, t: f32, parts: u8, y0: f32) {
        if self.day { return self.draw_day(pm, w, h, k, t, parts, y0); }
        pm.fill(Color::TRANSPARENT);
        let (wf, hf) = (w as f32 / k, h as f32 / k); // CSS pixels
        let scale = (wf / DW).max(hf / DH);
        let (ox, oy) = ((wf - DW * scale) / 2.0, (hf - DH * scale) / 2.0);
        let base = Transform::from_translate(0.0, -y0).pre_scale(k, k);
        let world = base.pre_translate(ox, oy).pre_scale(scale, scale);
        let (mx, my) = ((t * 0.18).sin() * 0.25, (t * 0.15).cos() * 0.12);
        self.xmas = XMAS.load(std::sync::atomic::Ordering::Relaxed);
        let xmas = self.xmas;
        let (mxp, myp) = (1070.0 - mx * 5.0, 330.0 + (t * 0.6).sin() * 5.0 - my * 3.0);
        if parts & SKY != 0 {

        // sky
        let sky = LinearGradient::new(Point::from_xy(0.0, 0.0), Point::from_xy(0.0, hf),
            vec![GradientStop::new(0.0, color(0x0b0b17)), GradientStop::new(0.55, color(0x1b1745)), GradientStop::new(1.0, color(0x3a2d86))],
            SpreadMode::Pad, Transform::identity()).unwrap();
        pm.fill_rect(Rect::from_xywh(0.0, 0.0, wf, hf).unwrap(), &paint(sky), base, None);

        // moon glow
        if let Some(gl) = RadialGradient::new(Point::from_xy(mxp, myp), Point::from_xy(mxp, myp), 560.0,
            vec![GradientStop::new(0.0, rgba(154, 139, 255, 0.38 + (t * 0.7).sin() * 0.07)), GradientStop::new(1.0, rgba(154, 139, 255, 0.0))],
            SpreadMode::Pad, Transform::identity()) {
            pm.fill_rect(Rect::from_xywh(-200.0, -200.0, DW + 400.0, DH + 400.0).unwrap(), &paint(gl), world, None);
        }

        }
        // stars and four-point sparks
        if parts & STARS != 0 {
        for s in &self.stars {
            let a = s.a * (0.55 + 0.45 * (t * s.s + s.p).sin());
            circle(pm, s.x - mx * 3.0, s.y - my * 2.0, s.r, rgba(255, 255, 255, a), world);
        }
        for &(x, y, s, p) in &self.sparks {
            let (sz, a) = (s * (0.85 + 0.15 * (t * 1.6 + p).sin()), 0.55 + 0.45 * (t * 1.6 + p).sin());
            spark(pm, x - mx * 4.0, y - my * 3.0, sz, a, world);
        }

        }
        // crescent moon: the moon minus a second circle
        if parts & MOON != 0 {
        let mut mask = Mask::new(pm.width(), pm.height()).unwrap();
        let mut cut = PathBuilder::new();
        cut.push_rect(Rect::from_xywh(-400.0, -400.0, DW + 800.0, DH + 800.0).unwrap());
        cut.push_circle(mxp + 100.0, myp - 50.0, 165.0);
        mask.fill_path(&cut.finish().unwrap(), FillRule::EvenOdd, true, world);
        if let (Some(mg), Some(moon)) = (LinearGradient::new(Point::from_xy(mxp - 200.0, myp - 200.0), Point::from_xy(mxp + 200.0, myp + 200.0),
            vec![GradientStop::new(0.0, color(0xd8d1ff)), GradientStop::new(1.0, color(0x8f7cff))], SpreadMode::Pad, Transform::identity()),
            PathBuilder::from_circle(mxp - 20.0, myp + 10.0, 215.0)) {
            pm.fill_path(&moon, &paint(mg), FillRule::Winding, world, Some(&mask));
        }

        }
        // hills back to front with parallax; trees stand on the middle one
        if parts & HILLS == 0 { return; }
        const SNOW_CAPS: [u32; 3] = [0x9aa7e0, 0x8593d2, 0x6a77bb];
        const LIGHTS: [(f32, f32); 13] = [(59., 64.), (69., 80.), (53., 96.), (62., 112.), (78., 112.), (46., 128.), (56., 144.), (80., 144.), (36., 160.), (65., 160.), (46., 176.), (86., 176.), (62., 48.)];
        const LIGHT_COLORS: [(u8, u8, u8); 3] = [(255, 77, 90), (255, 215, 94), (95, 224, 138)];
        let tree_k = k * scale;
        for i in 0..self.layers.len() {
            let (dx, dy) = { let l = &self.layers[i]; (-mx * l.par, -my * l.par * 0.5) };
            {
                let l = &self.layers[i];
                let mut p = Paint::default(); p.set_color(l.color);
                for &(x, h) in &l.cols { if let Some(r) = Rect::from_xywh(x + dx, h + dy, l.step * 2.0 + 1.0, DH + 400.0 - h) { pm.fill_rect(r, &p, world, None); } }
                if xmas {
                    p.set_color(color(SNOW_CAPS[i]));
                    for &(x, h) in &l.cols { if let Some(r) = Rect::from_xywh(x + dx, h + dy, l.step * 2.0 + 1.0, l.step * 1.1) { pm.fill_rect(r, &p, world, None); } }
                }
            }
            if i == 1 {
                let grounds: Vec<f32> = [150.0, 470.0, 900.0, 1300.0].iter().map(|&tx| Self::ground_at(&self.layers[1], tx)).collect();
                if xmas {
                    let sprite = self.tree_sprite(tree_k).cloned();
                    for (n_t, &tx) in [150.0f32, 470.0, 900.0, 1300.0].iter().enumerate() {
                        let g = grounds[n_t] + 24.0 + dy;
                        let tf = world.pre_translate(tx + dx + 6.0, g).pre_rotate(((t * 0.8 + tx).sin() * 0.012).to_degrees());
                        if let Some(img) = &sprite {
                            let st = tf.pre_translate(-60.0, -210.0).pre_scale(120.0 / img.width() as f32, 210.0 / img.height() as f32);
                            pm.draw_pixmap(0, 0, img.as_ref(), &tiny_skia::PixmapPaint::default(), st, None);
                        }
                        for (n, &(lx, ly)) in LIGHTS.iter().enumerate() {
                            let (r, gg, b) = LIGHT_COLORS[n % 3];
                            let a = 0.25 + 0.75 * (t * 2.2 + n as f32 * 1.7 + tx).sin().powi(2);
                            let (cx, cy) = (lx - 60.0, ly - 210.0);
                            if let Some(gl) = RadialGradient::new(Point::from_xy(cx, cy), Point::from_xy(cx, cy), 13.0,
                                vec![GradientStop::new(0.0, rgba(r, gg, b, a)), GradientStop::new(1.0, rgba(r, gg, b, 0.0))], SpreadMode::Pad, Transform::identity()) {
                                pm.fill_rect(Rect::from_xywh(cx - 13.0, cy - 13.0, 26.0, 26.0).unwrap(), &paint(gl), tf, None);
                            }
                        }
                    }
                } else {
                    let mut p = Paint::default(); p.set_color(color(0x120f33));
                    for (n_t, &tx) in [150.0f32, 470.0, 900.0, 1300.0].iter().enumerate() {
                        let (g, x, sway) = (grounds[n_t] + 20.0 + dy, tx + dx, (t * 0.8 + tx).sin() * 1.2);
                        for (rx, ry, rw, rh) in [(x, g - 110.0, 12.0, 110.0), (x - 24.0 + sway, g - 170.0, 60.0, 32.0), (x - 12.0 + sway, g - 202.0, 36.0, 32.0), (x - 24.0 + sway, g - 138.0, 60.0, 30.0)] {
                            pm.fill_rect(Rect::from_xywh(rx, ry, rw, rh).unwrap(), &p, world, None);
                        }
                    }
                }
            }
        }

    }

    /// Day picture `i` at `ppu` pixels a scene unit (made the first time that size is asked for; two sizes are kept).
    fn day_sprite(&mut self, i: usize, ppu: f32) -> Option<&Pixmap> {
        let svg = self.day_svg.get(i)?.as_ref()?;
        let cache = &mut self.day_px[i];
        if !cache.iter().any(|(_, k)| (k - ppu).abs() <= 0.001) {
            let (_, _, bw, bh) = DAY_BOX[i];
            let (w, h) = ((bw * ppu).ceil().max(1.0) as u32, (bh * ppu).ceil().max(1.0) as u32);
            let mut pm = Pixmap::new(w, h)?;
            let size = svg.size();
            resvg::render(svg, Transform::from_scale(w as f32 / size.width(), h as f32 / size.height()), &mut pm.as_mut());
            if cache.len() >= 2 { cache.remove(0); }
            cache.push((pm, ppu));
        }
        cache.iter().find(|(_, k)| (k - ppu).abs() <= 0.001).map(|(p, _)| p)
    }

    /// The sunny day (background-day.js): `parts` as in draw(); MOON is the sun's disc and CLOUDS the clouds, which
    /// only the blurred copy needs (Slint draws the sharp ones).
    fn draw_day(&mut self, pm: &mut Pixmap, w: u32, h: u32, k: f32, t: f32, parts: u8, y0: f32) {
        pm.fill(Color::TRANSPARENT);
        let (wf, hf) = (w as f32 / k, h as f32 / k);
        let scale = (wf / DW).max(hf / DH);
        let (ox, oy) = ((wf - DW * scale) / 2.0, (hf - DH * scale) / 2.0);
        let base = Transform::from_translate(0.0, -y0).pre_scale(k, k);
        let world = base.pre_translate(ox, oy).pre_scale(scale, scale);
        let (mx, my) = ((t * 0.18).sin() * 0.25, (t * 0.15).cos() * 0.12);
        let xmas = self.xmas;
        let (sx, sy) = (1070.0 - mx * 5.0, 330.0 + (t * 0.6).sin() * 5.0 - my * 3.0);
        let ppu = k * scale;
        // a picture's box in scene units at (x, y), with an opacity
        let put = |pm: &mut Pixmap, img: &Pixmap, tf: Transform, bw: f32, bh: f32, a: f32| {
            let st = tf.pre_scale(bw / img.width() as f32, bh / img.height() as f32);
            pm.draw_pixmap(0, 0, img.as_ref(), &tiny_skia::PixmapPaint { opacity: a, quality: tiny_skia::FilterQuality::Bilinear, ..Default::default() }, st, None);
        };
        if parts & SKY != 0 {
            let stops: [(f32, u32); 4] = if xmas { [(0.0, 0x7fa9d4), (0.4, 0xa9c8e4), (0.75, 0xd7e7f4), (1.0, 0xf5f9fd)] } else { [(0.0, 0x4fa9f5), (0.38, 0x7cc6fb), (0.7, 0xbfe6ff), (1.0, 0xfff1c9)] };
            let sky = LinearGradient::new(Point::from_xy(0.0, 0.0), Point::from_xy(0.0, hf), stops.iter().map(|&(o, c)| GradientStop::new(o, color(c))).collect(), SpreadMode::Pad, Transform::identity()).unwrap();
            pm.fill_rect(Rect::from_xywh(0.0, 0.0, wf, hf).unwrap(), &paint(sky), base, None);
            if let Some(gl) = RadialGradient::new(Point::from_xy(sx, sy), Point::from_xy(sx, sy), 760.0,
                vec![GradientStop::new(0.0, rgba(255, 246, 196, 0.55 + (t * 0.7).sin() * 0.05)), GradientStop::new(0.35, rgba(255, 236, 160, 0.2)), GradientStop::new(1.0, rgba(255, 236, 160, 0.0))],
                SpreadMode::Pad, Transform::identity()) {
                pm.fill_rect(Rect::from_xywh(-200.0, -200.0, DW + 400.0, DH + 400.0).unwrap(), &paint(gl), world, None);
            }
            if let Some(img) = self.day_sprite(RAYS, ppu).cloned() {
                let a = (0.9 + (t * 0.9).sin() * 0.1) * if xmas { 0.45 } else { 1.0 };
                put(pm, &img, world.pre_translate(sx, sy).pre_rotate((t * 0.035).to_degrees()).pre_translate(-450.0, -450.0), 900.0, 900.0, a);
            }
        }
        if parts & MOON != 0 {
            if let Some(img) = self.day_sprite(SUN, ppu).cloned() { put(pm, &img, world.pre_translate(sx - 235.0, sy - 235.0), 470.0, 470.0, if xmas { 0.9 } else { 1.0 }); }
        }
        if parts & CLOUDS != 0 {
            for i in 0..self.clouds.len() {
                let (n, x, y, cw, ch, a) = { let c = &self.clouds[i]; (c.n, c.x_at(t) - mx * c.par, c.y - my * c.par * 0.5, c.w, c.h, c.a) };
                if let Some(img) = self.day_sprite(CLOUD + n, ppu).cloned() { put(pm, &img, world.pre_translate(x, y), cw, ch, a); }
            }
        }
        if parts & HILLS == 0 { return; }
        for i in 0..3 {
            let (dx, dy) = (-mx * HILL_PAR[i], -my * HILL_PAR[i] * 0.5);
            let n = if xmas { XHILL } else { HILL } + i;
            let (bx, by, bw, bh) = DAY_BOX[n];
            if let Some(img) = self.day_sprite(n, ppu) {
                let st = world.pre_translate(bx + dx, by + dy).pre_scale(bw / img.width() as f32, bh / img.height() as f32);
                pm.draw_pixmap(0, 0, img.as_ref(), &tiny_skia::PixmapPaint::default(), st, None);
            }
            if i != 1 { continue; }
            // oaks (snowy firs at Christmas) on the middle hill, swaying a little
            let grounds: Vec<f32> = [150.0, 470.0, 900.0, 1300.0].iter().map(|&tx| Self::ground_at(&self.layers[1], tx)).collect();
            if let Some(img) = self.day_sprite(if xmas { XTREE } else { TREE }, ppu).cloned() {
                for (j, &tx) in [150.0f32, 470.0, 900.0, 1300.0].iter().enumerate() {
                    let tf = world.pre_translate(tx + dx + 6.0, grounds[j] + 24.0 + dy).pre_rotate(((t * 0.8 + tx).sin() * 0.012).to_degrees());
                    put(pm, &img, tf.pre_translate(-60.0, -210.0), 120.0, 210.0, 1.0);
                }
            }
            // butterflies wandering over the grass (not at Christmas)
            if !xmas {
                for f in &self.flies {
                    let x = (f.x + f.dir * 9.0 * t + 40.0 * (t * 0.23 * f.s + f.p).sin()).rem_euclid(DW + 40.0) - 20.0 + dx;
                    let y = (f.y + 26.0 * (t * 0.31 * f.s + f.p * 1.3).sin()).clamp(520.0, 840.0) + dy;
                    let flap = (t * 9.0 + f.p * 4.0).cos().abs();
                    let mut p = Paint::default(); p.set_color(Color::from_rgba8(f.c.0, f.c.1, f.c.2, 255)); p.anti_alias = true;
                    for (side, rot) in [(-1.0f32, -0.3f32), (1.0, 0.3)] {
                        let rx = 5.0 * flap + 0.5;
                        if let Some(o) = Rect::from_xywh(-rx, -6.0, rx * 2.0, 12.0).and_then(PathBuilder::from_oval) {
                            pm.fill_path(&o, &p, FillRule::Winding, world.pre_translate(x + side * 4.0 * flap, y - 2.0).pre_rotate(rot.to_degrees()), None);
                        }
                    }
                    p.set_color(color(0x2b3a55));
                    pm.fill_rect(Rect::from_xywh(x - 1.0, y - 5.0, 2.0, 9.0).unwrap(), &p, world, None);
                }
            }
        }
    }

    /// The moon's crescent alone, 430 x 430 scene units at `ppu` pixels a unit; Slint moves it.
    pub fn moon_sprite(ppu: f32) -> Pixmap {
        let n = (430.0 * ppu).ceil().max(1.0) as u32;
        let mut pm = Pixmap::new(n, n).unwrap();
        let tf = Transform::from_scale(ppu, ppu).pre_translate(235.0, 205.0);
        let mut mask = Mask::new(n, n).unwrap();
        let mut cut = PathBuilder::new();
        cut.push_rect(Rect::from_xywh(-300.0, -300.0, 600.0, 600.0).unwrap());
        cut.push_circle(100.0, -50.0, 165.0);
        mask.fill_path(&cut.finish().unwrap(), FillRule::EvenOdd, true, tf);
        if let (Some(mg), Some(moon)) = (LinearGradient::new(Point::from_xy(-200.0, -200.0), Point::from_xy(200.0, 200.0),
            vec![GradientStop::new(0.0, color(0xd8d1ff)), GradientStop::new(1.0, color(0x8f7cff))], SpreadMode::Pad, Transform::identity()),
            PathBuilder::from_circle(-20.0, 10.0, 215.0)) {
            pm.fill_path(&moon, &paint(mg), FillRule::Winding, tf, Some(&mask));
        }
        pm
    }

    /// Where the hills layer starts, in window pixels: above the highest hill top and tree.
    fn hills_top(&self, w: u32, h: u32, k: f32) -> f32 {
        let (wf, hf) = (w as f32 / k, h as f32 / k);
        let scale = (wf / DW).max(hf / DH);
        let oy = (hf - DH * scale) / 2.0;
        let mut top = self.layers.iter().flat_map(|l| l.cols.iter().map(|c| c.1)).fold(f32::MAX, f32::min);
        for tx in [150.0f32, 470.0, 900.0, 1300.0] { top = top.min(Self::ground_at(&self.layers[1], tx) + 24.0 - 225.0); }
        if self.day { top = top.min(600.0); } // the day hills' pictures start at 610 and sway a few units
        (((oy + (top - 12.0) * scale) * k).floor()).clamp(0.0, h as f32 - 1.0)
    }

    /// The sky without snow and the shooting star (Slint draws those) at `w` x `h` pixels, and the glass's blurred copy
    /// at the same size: drawn at a quarter of the size, blurred, then scaled back up, so panels can show it 1:1.
    pub fn update(&mut self, w: u32, h: u32, k: f32, t: f32) {
        let (w, h) = (w.max(1), h.max(1));
        let (sw, sh) = ((w as f32 / 4.0).round().max(1.0) as u32, (h as f32 / 4.0).round().max(1.0) as u32);
        let c = std::time::Instant::now();
        let n = self.updates;
        self.updates = n.wrapping_add(1);
        let xmas = XMAS.load(std::sync::atomic::Ordering::Relaxed);
        let day = DAY.load(std::sync::atomic::Ordering::Relaxed);
        let switched = day != self.day || xmas != self.xmas;
        self.day = day;
        self.xmas = xmas;
        let resized = switched || self.sharp.width() != w || self.sharp.height() != h;
        let mut small = Pixmap::new(sw, sh).unwrap();
        // the whole scene small and blurred, for the glass: every other update (it changes very little)
        self.new_blur = resized || n % 2 == 0;
        self.new_back = resized || n % 3 == 0;
        if self.new_blur {
            self.draw(&mut small, sw, sh, k / 4.0, t, SKY | MOON | CLOUDS | HILLS, 0.0); // stars don't show once blurred
            let b = blur(&small);
            self.blurred = upscale(&b, w, h);
        }
        let c1 = c.elapsed();
        let c2 = c1;
        let c3 = c.elapsed();
        // the sky and glow (smooth, so drawn small and scaled up): every third update, the glow moves slowly
        if self.new_back {
            if day {
                // the sun's rays have edges, so the day sky is drawn at half the size rather than a quarter
                let (hw, hh) = ((w as f32 / 2.0).round().max(1.0) as u32, (h as f32 / 2.0).round().max(1.0) as u32);
                let mut half = Pixmap::new(hw, hh).unwrap();
                self.draw(&mut half, hw, hh, k / 2.0, t, SKY, 0.0);
                self.sharp = upscale(&half, w, h);
            } else {
                self.draw(&mut small, sw, sh, k / 4.0, t, SKY, 0.0);
                self.sharp = upscale(&small, w, h);
            }
        }
        // the hills sharp, from their top down
        let y0 = self.hills_top(w, h, k);
        let mut hills = Pixmap::new(w, h - y0 as u32).unwrap();
        self.draw(&mut hills, w, h, k, t, HILLS, y0);
        self.hills = hills;
        self.hills_y = y0 / k;
        let c4 = c.elapsed();
        if std::env::var("VESPER_DBG").map(|v| v.contains("time")).unwrap_or(false) {
            use std::io::Write;
            if let Ok(mut f) = std::fs::OpenOptions::new().create(true).append(true).open(std::env::temp_dir().join("vesper-time.txt")) {
                let _ = writeln!(f, "small {:?} blur {:?} up {:?} full {:?}", c1, c2 - c1, c3 - c2, c4 - c3);
            }
        }
    }
}

/// Bilinear scale of a premultiplied pixmap to `w` x `h`: each source row is widened once, then output rows blend
/// the two widened rows around them.
fn upscale(src: &Pixmap, w: u32, h: u32) -> Pixmap {
    let (sw, sh, w, h) = (src.width() as usize, src.height() as usize, w as usize, h as usize);
    let sd = src.data();
    let cols: Vec<(usize, usize, u16)> = (0..w).map(|x| {
        let p = ((x as f32 + 0.5) * sw as f32 / w as f32 - 0.5).clamp(0.0, (sw - 1) as f32);
        let x0 = p as usize;
        (x0 * 4, (x0 + 1).min(sw - 1) * 4, ((p - x0 as f32) * 256.0) as u16)
    }).collect();
    let wide: Vec<Vec<u16>> = (0..sh).map(|y| {
        let r = &sd[y * sw * 4..][..sw * 4];
        let mut out = vec![0u16; w * 4];
        for (x, &(a, b, f)) in cols.iter().enumerate() {
            for c in 0..4 { out[x * 4 + c] = ((r[a + c] as u32 * (256 - f as u32) + r[b + c] as u32 * f as u32) >> 4) as u16; }
        }
        out
    }).collect();
    let mut out = Pixmap::new(w as u32, h as u32).unwrap();
    for (y, row) in out.data_mut().chunks_exact_mut(w * 4).enumerate() {
        let p = ((y as f32 + 0.5) * sh as f32 / h as f32 - 0.5).clamp(0.0, (sh - 1) as f32);
        let y0 = p as usize;
        let (r0, r1, f) = (&wide[y0], &wide[(y0 + 1).min(sh - 1)], ((p - y0 as f32) * 256.0) as u32);
        for ((o, &a), &b) in row.iter_mut().zip(r0.iter()).zip(r1.iter()) {
            *o = ((a as u32 * (256 - f) + b as u32 * f) >> 12) as u8;
        }
    }
    out
}

fn paint(shader: Shader<'static>) -> Paint<'static> { Paint { shader, anti_alias: true, ..Default::default() } }

fn circle(pm: &mut Pixmap, x: f32, y: f32, r: f32, c: Color, tf: Transform) {
    if let Some(path) = PathBuilder::from_circle(x, y, r) {
        let mut p = Paint::default(); p.set_color(c); p.anti_alias = true;
        pm.fill_path(&path, &p, FillRule::Winding, tf, None);
    }
}

fn spark(pm: &mut Pixmap, x: f32, y: f32, s: f32, a: f32, tf: Transform) {
    let mut pb = PathBuilder::new();
    pb.move_to(x, y - s); pb.line_to(x + s * 0.26, y - s * 0.26); pb.line_to(x + s, y); pb.line_to(x + s * 0.26, y + s * 0.26);
    pb.line_to(x, y + s); pb.line_to(x - s * 0.26, y + s * 0.26); pb.line_to(x - s, y); pb.line_to(x - s * 0.26, y - s * 0.26); pb.close();
    if let Some(path) = pb.finish() {
        let mut p = Paint::default(); p.set_color(rgba(255, 255, 255, a)); p.anti_alias = true;
        pm.fill_path(&path, &p, FillRule::Winding, tf, None);
    }
}

/// Box-blurred three times (close to a gaussian; radius 4 at a quarter of the size is about 16 px at full size) and
/// made 30% more saturated.
fn blur(src: &Pixmap) -> Pixmap {
    let (w, h) = (src.width() as usize, src.height() as usize);
    let mut buf: Vec<[f32; 4]> = src.data().chunks_exact(4).map(|p| [p[0] as f32, p[1] as f32, p[2] as f32, p[3] as f32]).collect();
    for _ in 0..3 { box_pass(&mut buf, w, h, 4, true); box_pass(&mut buf, w, h, 4, false); }
    let mut out = Pixmap::new(w as u32, h as u32).unwrap();
    for (o, px) in out.data_mut().chunks_exact_mut(4).zip(buf) {
        let l = 0.2126 * px[0] + 0.7152 * px[1] + 0.0722 * px[2];
        for c in 0..3 { o[c] = (l + (px[c] - l) * 1.3).clamp(0.0, px[3]) as u8; }
        o[3] = px[3] as u8;
    }
    out
}

fn box_pass(buf: &mut [[f32; 4]], w: usize, h: usize, r: usize, horizontal: bool) {
    let (n, lines) = if horizontal { (w, h) } else { (h, w) };
    let idx = |line: usize, i: usize| if horizontal { line * w + i } else { i * w + line };
    let mut tmp = vec![[0f32; 4]; n];
    let norm = 1.0 / (2 * r + 1) as f32;
    for line in 0..lines {
        let mut acc = [0f32; 4];
        for j in 0..=2 * r { let i = j.saturating_sub(r).min(n - 1); let p = buf[idx(line, i)]; for c in 0..4 { acc[c] += p[c]; } }
        for i in 0..n {
            tmp[i] = acc.map(|v| v * norm);
            let add = buf[idx(line, (i + r + 1).min(n - 1))];
            let sub = buf[idx(line, i.saturating_sub(r))];
            for c in 0..4 { acc[c] += add[c] - sub[c]; }
        }
        for i in 0..n { buf[idx(line, i)] = tmp[i]; }
    }
}
