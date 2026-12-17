//! `app.opener().open_path(..)` / `open_url(..)`: opens a folder or address with the system's default app.
pub struct Opener;

pub trait OpenerExt {
    fn opener(&self) -> Opener { Opener }
}
impl OpenerExt for tauri::AppHandle {}

fn open(target: &str) -> std::io::Result<()> {
    #[cfg(windows)]
    { std::process::Command::new("explorer").arg(target).spawn().map(|_| ()) }
    #[cfg(target_os = "macos")]
    { std::process::Command::new("open").arg(target).spawn().map(|_| ()) }
    #[cfg(all(unix, not(target_os = "macos")))]
    { std::process::Command::new("xdg-open").arg(target).spawn().map(|_| ()) }
}

impl Opener {
    pub fn open_path(&self, path: impl AsRef<str>, _with: Option<&str>) -> std::io::Result<()> { open(path.as_ref()) }
    pub fn open_url(&self, url: impl AsRef<str>, _with: Option<&str>) -> std::io::Result<()> { open(url.as_ref()) }
}
