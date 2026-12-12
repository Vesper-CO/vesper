# Rebrand

`rebrand.py` and `patches/` are copied from [Vesper-CO/vesper-rust](https://github.com/Vesper-CO/vesper-rust) at commit a3c8882. That repository's workflow runs the same script on Horizon's source for desktop Vesper. When it changes there, copy it here as well.

It renames Horizon's client to Vesper: the window, the loading screen, the title screen, settings, every language file and other on-screen text. It also switches off Horizon's telemetry, cosmetics and Discord presence, and adds Vesper's HUD editor to the pause menu.

`../build.sh` runs it on the Horizon checkout before `../prepare.py` applies the iOS changes. If a required edit no longer matches, the build stops, so a half-renamed game is never built.
