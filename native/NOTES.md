# vesper-native (on hold)

A Slint rebuild of the desktop launcher without WebView2. Paused on 2026-12-15; the shipping launcher is still the Tauri one in `src/` + `src-tauri/`.

Done: the Instances page (title bar, sidebar, cards, + button), the night/Christmas sky in `ui/sky.slint`, glass panels from a
blurred quarter-size copy of the sky (`src/background.rs`), Windows 11 rounded corners and shadow.

How it draws (Slint's own software renderer, no GPU):
- The window, 60 times a second: stars, sparks, shooting star, moon (a picture made once, moved) and snow, over pictures
  from the worker.
- A worker thread (background.rs), 30 times a second: the hills with trees and lights; the sky and moon glow every third
  update; the blurred copy for the glass every other update. Pictures are handed over on the window's tick so they cost
  no extra redraws.
- Build with `opt-level = 3`; size optimisation made drawing about twice as slow.

Measured on 2026-12-15, back to back on the same machine (the current app on the page it opens to, the new one on Instances):

| | current (WebView2) | new (Slint, software) |
|---|---|---|
| processes | 7 | 1 |
| CPU (% of one core) | 245% | 112% |
| GPU use | 22.9% | 0% |
| GPU memory | 210 MB | 0 MB |
| private memory | 491 MB | 32 MB |
| working set | 559 MB | 50 MB |
| frame rate | not measured | 60-61, steady |

`VESPER_DBG` (comma list) switches parts off for testing: stars, snow, paths, glass, shadow, hills, blur, anim, empty,
60 (30 fps), time (worker timings to %TEMP%\vesper-time.txt). `cargo build --release --features console` keeps a console
so `SLINT_DEBUG_PERFORMANCE=refresh_lazy,console` can print the frame rate.

## Pages

Every screen is in: Home (`ui/pages/home.slint`), Instances, Mod Library, In-game HUD, Accounts, Settings, and the
What's new window (in `ui/app.slint`). Shared pieces are in `ui/widgets.slint`, colours in `ui/theme.slint`.

`src/data.rs` fills them: instances, accounts (names and skins only), settings and hud.json from %APPDATA%\Vesper
(read only for now), Mojang's news and Modrinth results from the web, and What's new from `src/js/changelog.js`.
Buttons that would change something (Play, Install, Add account, saving settings) aren't connected yet.

`VESPER_PAGE=0`..`5` opens on that page and `6` opens What's new, for screenshots.

With all pages in: Home 130% CPU, Instances 117%, GPU 0, about 45 MB private memory.

## Buttons

The launcher's backend (`src-tauri/src`) is built into this app unchanged: `shim/` holds a tiny stand-in for the
parts of Tauri it uses (events, shared state, `#[tauri::command]`, opening folders). `src/app.rs` wires every page to
it, so Play, installs, sign-in and saving behave like the current launcher and write the same files.

Connected: Play / Stop with stages and the progress dock, favourites (kept in `native-favourites.json`), folder,
New / Edit instance, delete, Mods and packs, Boost FPS, HUD on/off; Mod Library search (Modrinth, Horizon for Rust
instances), install, modpacks, the Installed tab (switch, remove, update all); sign-in, use and remove account;
settings, storage, update check, Send to phone; the HUD editor (drag, on/off, size, opacity, corners, presets, reset).

Also in: the game log (Stop, Copy, Clear), CurseForge as a source, the Rust edition's Horizon library (types, sorts,
built-in switches, Update the game), the + menu (new instance, import a modpack, open the data folder), folding the
menu (Ctrl+B), Christmas off (colours, snow and trees change live), the full HUD editor (text, colours, border,
padding, add-on elements), and the page animations (cards rising in, cursor spotlight, button ripple).

Not yet: project details windows, the light theme, updating in place (the update check opens the site), the 3D card
tilt (Slint can only rotate flat), and the one-column HUD layout for narrow windows.

`VESPER_TEST=form|fabric|installed|search|ask|update|console|collapse|rust|cf|toast|switch` presses buttons that only
read or ask, or shows something without touching your files, for checking. `VESPER_TEST_WAIT=ms` sets when (default
1500). `VESPER_SCROLL=px` opens pages scrolled down. `VESPER_DUMP=dir` writes each page's data as JSON and exits.
