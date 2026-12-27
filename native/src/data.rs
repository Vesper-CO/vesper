//! Small helpers for the pages: labels in the launcher's wording, Mojang's news, pictures from the web (decoded on
//! worker threads into pixel buffers), player heads and What's new.

use serde_json::Value;
use slint::{Rgba8Pixel, SharedPixelBuffer};

pub type Pixels = SharedPixelBuffer<Rgba8Pixel>;

pub fn loader_name(l: &str) -> &'static str {
    match l { "vanilla" => "Vanilla", "fabric" => "Fabric", "quilt" => "Quilt", "forge" => "Forge", "neoforge" => "NeoForge", "rust" => "Rust", "bedrock" => "Bedrock", _ => "Vanilla" }
}

/// '5120' MB as "5 GB", '5632' as "5.5 GB" (ramLabel in util.js)
pub fn ram_label(mb: u64) -> String {
    if mb % 1024 == 0 { format!("{} GB", mb / 1024) } else { format!("{:.1} GB", mb as f64 / 1024.0) }
}

/// "Played 3 days ago" (ago in util.js)
pub fn ago(ts: u64) -> String {
    if ts == 0 { return "Never played".into(); }
    let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_secs()).unwrap_or(0);
    let s = now.saturating_sub(ts);
    let (n, unit) = if s < 60 { return "Played just now".into() } else if s < 3600 { (s / 60, "minute") } else if s < 86400 { (s / 3600, "hour") } else { (s / 86400, "day") };
    format!("Played {n} {unit}{} ago", if n == 1 { "" } else { "s" })
}

fn get(url: &str, limit: u64) -> Option<Vec<u8>> {
    use std::io::Read;
    let mut bytes = Vec::new();
    ureq::get(url).set("User-Agent", "Vesper").timeout(std::time::Duration::from_secs(15)).call().ok()?.into_reader().take(limit).read_to_end(&mut bytes).ok()?;
    Some(bytes)
}

/// A picture from the web (or one inside a data: address) as pixels, shrunk to at most `max` pixels wide.
pub fn picture(url: &str, max: u32) -> Option<Pixels> {
    let bytes = match url.strip_prefix("data:") {
        Some(d) => { use base64::Engine; base64::engine::general_purpose::STANDARD.decode(d.split_once(',')?.1).ok()? }
        None => get(url, 8 << 20)?,
    };
    let img = image::load_from_memory(&bytes).ok()?;
    let img = if img.width() > max { img.resize(max, max * 4, image::imageops::FilterType::Triangle) } else { img };
    let rgba = img.to_rgba8();
    Some(SharedPixelBuffer::clone_from_slice(rgba.as_raw(), rgba.width(), rgba.height()))
}

/// The 8x8 face and hat of a skin (mc-heads' copy when the account has no skin address).
pub fn head(uuid: &str, skin: &str) -> Option<(Pixels, Pixels)> {
    let url = if skin.is_empty() { format!("https://mc-heads.net/skin/{uuid}") } else { skin.to_string() };
    let img = image::load_from_memory(&get(&url, 2 << 20)?).ok()?.to_rgba8();
    let cut = |x0: u32, y0: u32| {
        let mut buf = Pixels::new(8, 8);
        for (i, px) in buf.make_mut_slice().iter_mut().enumerate() {
            let (x, y) = (x0 + i as u32 % 8, y0 + i as u32 / 8);
            let p = if x < img.width() && y < img.height() { img.get_pixel(x, y).0 } else { [0, 0, 0, 0] };
            *px = Rgba8Pixel { r: p[0], g: p[1], b: p[2], a: p[3] };
        }
        buf
    };
    Some((cut(8, 8), cut(40, 8)))
}

pub struct News { pub title: String, pub version: String, pub image: String }

/// Mojang's Java patch notes, newest first (mojang.rs get_news).
pub fn news() -> Option<Vec<News>> {
    let v: Value = serde_json::from_slice(&get("https://launchercontent.mojang.com/v2/javaPatchNotes.json", 8 << 20)?).ok()?;
    let mut e = v["entries"].as_array().cloned().unwrap_or_default();
    e.sort_by(|a, b| b["date"].as_str().unwrap_or("").cmp(a["date"].as_str().unwrap_or("")));
    Some(e.into_iter().take(6).map(|x| {
        let img = x["image"]["url"].as_str().unwrap_or("");
        let image = if img.starts_with("http") || img.is_empty() { img.to_string() } else { format!("https://launchercontent.mojang.com/{}", img.trim_start_matches('/')) };
        News { title: x["title"].as_str().unwrap_or_default().into(), version: x["version"].as_str().unwrap_or_default().into(), image }
    }).collect())
}

/// 12 345 as "12.3K" (fmtNum in util.js)
pub fn fmt_num(n: u64) -> String {
    if n >= 1_000_000 { format!("{:.1}M", n as f64 / 1e6) } else if n >= 1000 { format!("{:.1}k", n as f64 / 1e3) } else { n.to_string() }
}

pub fn bytes(n: u64) -> String {
    if n >= 1 << 30 { format!("{:.1} GB", n as f64 / (1u64 << 30) as f64) } else { format!("{} MB", (n / 1_048_576).max(1)) }
}

pub struct Release { pub version: String, pub date: String, pub title: String, pub items: Vec<String> }

/// The releases listed in src/js/changelog.js, read as text: each entry's version, date, title and items.
pub fn changelog(js: &str) -> Vec<Release> {
    // a JS string in single quotes starting at `i` (just after the quote), with \' and \\ escapes
    fn string(s: &[u8], mut i: usize) -> (String, usize) {
        let mut out = Vec::new();
        while i < s.len() && s[i] != b'\'' {
            if s[i] == b'\\' && i + 1 < s.len() { out.push(s[i + 1]); i += 2; } else { out.push(s[i]); i += 1; }
        }
        (String::from_utf8_lossy(&out).into_owned(), i + 1)
    }
    let s = js.as_bytes();
    let field = |from: usize, key: &str| -> Option<(String, usize)> {
        let k = format!("{key}: '");
        let at = js[from..].find(&k)? + from + k.len();
        Some(string(s, at))
    };
    let mut out = Vec::new();
    let mut pos = 0;
    while let Some((version, p)) = field(pos, "version") {
        let Some((date, p)) = field(p, "date") else { break };
        let Some((title, p)) = field(p, "title") else { break };
        let Some(open) = js[p..].find("items: [").map(|o| o + p + 8) else { break };
        let mut items = Vec::new();
        let mut i = open;
        loop {
            while i < s.len() && (s[i] as char).is_whitespace() || (i < s.len() && s[i] == b',') { i += 1; }
            if i >= s.len() || s[i] == b']' { break; }
            if s[i] == b'\'' { let (t, n) = string(s, i + 1); items.push(t); i = n; } else { i += 1; }
        }
        out.push(Release { version, date, title, items });
        pos = i;
    }
    out
}

/// "2026-12-15" as "December 15, 2026"
pub fn long_date(d: &str) -> String {
    const M: [&str; 12] = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
    let p: Vec<u32> = d.split('-').filter_map(|x| x.parse().ok()).collect();
    if p.len() == 3 && (1..=12).contains(&p[1]) { format!("{} {}, {}", M[p[1] as usize - 1], p[2], p[0]) } else { d.into() }
}
