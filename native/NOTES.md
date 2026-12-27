# vesper-native

A Slint rebuild of the desktop launcher without WebView2. It ships next to the Tauri launcher (`src/` + `src-tauri/`)
from the next release on, as `Vesper-native-windows-x64.exe` (see Releases below).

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

Every screen is in: Home (`ui/pages/home.slint`), Instances, Mod Library (with Bedrock's own content in `bedrock.slint`), In-game HUD, Accounts, Settings, and the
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

Also in: Light (the sunny day of background-day.js: sky, sun and turning rays, drifting clouds, dust, birds, the day
hills and oaks with butterflies, snowy versions at Christmas; every colour follows the theme), the project details
window (click a Mod Library row: Description, Gallery, Versions with their own Install buttons, Changelog; the Horizon
library's window with its notes, versions and Open page), updating in place, the card tilt (suggested: Slint can only
rotate flat, so cards lean toward the cursor and their shadow falls the other way), and the HUD page in one column
under 960 px.

Not yet: descriptions are shown as plain text (headings, lists and code kept; pictures, tables and link addresses left
out), and text can't be selected.

## Releases and updates

`release.yml` builds this app in the Windows job, signs it with the same key as the launcher's updates
(`tauri signer sign`, the TAURI_SIGNING_PRIVATE_KEY secret) and uploads `Vesper-native-windows-x64.exe` + `.sig`.
`scripts/make-latest-json.mjs` lists it in latest.json as `native-windows-x86_64`, a platform name the launcher's
own updater doesn't read. A failed native build leaves it out of that release without stopping the rest.

The app checks latest.json (on start when "Check for updates" is on, and from Settings). When the release has its
exe, "Update now" downloads it with the progress dock, checks the signature against the key in
`src-tauri/tauri.conf.json` (`src/updater.rs`), renames the running exe to `vesper-native.old.exe`, puts the new one in
its place, starts it and closes; the old file is removed on the next start. In a folder it can't write to, it says so.
A release without the exe offers the website instead.

`VESPER_TEST=form|fabric|installed|search|ask|update|console|collapse|rust|cf|toast|switch|light|lightxmas|project|horizonproject` presses buttons that only
read or ask, or shows something without touching your files, for checking. `VESPER_TEST_WAIT=ms` sets when (default
1500). `VESPER_SCROLL=px` opens pages scrolled down. `light`
and `lightxmas` show Light without saving it. `VESPER_VERIFY=file,sigfile` checks a file against the update key and
writes the answer to `%TEMP%\vesper-verify.txt`. `VESPER_DUMP=dir` writes each page's data as JSON and exits.
