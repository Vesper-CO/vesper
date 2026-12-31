# Making your own mod for Vesper on iPhone

The Java game on iPhone is [Horizon](https://github.com/horizon-rust/horizon). It loads two kinds of mods:

- **Native mods** are compiled into the app when it's built (`native_mods.py`, from Horizon's mod
  library). A player can't add a native mod on the phone, because iOS only runs code Apple signed into the app.
- **Wasm mods** (`.hmod` files with a `mod.wasm` in them) can be added by anyone. This is how you make your own.

## What the iPhone needs

- **The game's wasm standard library member** (`horizon-wasm-std.wasm`). Every wasm mod links against it.
  Vesper 1.1.0 and older didn't include it, so every wasm mod showed
  "Not loaded: this game has no wasm standard library member". Newer builds include it.
- **The interpreter.** An iPhone app can't compile code at run time (no JIT), so wasm mods run in
  wasmtime's interpreter (Pulley). They work the same, only slower than on a computer. Keep heavy work out of
  per-tick and per-frame hooks.

## Building a mod that loads

1. Install the mod tool from **the same Horizon commit the iPhone build plays**: `HORIZON_SHA` in
   [build.sh](build.sh). A tool from another commit can name things differently from the game's std member,
   and the game then refuses the mod (the reason shows in red in the mod list).

   ```sh
   cargo install --locked --git https://github.com/horizon-rust/horizon --rev <HORIZON_SHA> cargo-horizon-mod
   ```

2. Write the mod against `mod_api`. Horizon's guide is in its repository under
   `docs/modding/src/how-to/wasm-mods.md`, with a small example in `docs/modding/examples/wasm-hello`.
   Set `[package.metadata.horizon] sdk` to the same commit.
3. Build it:

   ```sh
   cargo horizon-mod build --wasm
   ```

   This writes `mod.wasm`, records it in `[wasm]` in `horizon-mod.toml`, and packs
   `target/horizon-mod/<id>.hmod`. Don't edit `[wasm]` by hand. If your mod uses library mods,
   rebuild those with the same tool too.
4. Put the `.hmod` on the phone: in Vesper, Java › Library › **Add from Files** (on Android, **Add from this phone**). Or copy it with the Files app
   into **On My iPhone → Vesper → Horizon → game → horizon-mods** (a profile other than Default uses
   `Horizon/profiles/<profile>/horizon-mods`). Restart the game.

## When the mod list says "Not loaded"

The red text names the reason:

| Message | What to change |
|---|---|
| this game has no wasm standard library member | Update Vesper (1.1.1 or later). |
| … built against different mod APIs / toolchain … | Rebuild with `cargo-horizon-mod` from the commit in `HORIZON_SHA`. Rebuild library mods with it too. |
| declares … MiB of memory (wasm_memory_mib) … | Lower `wasm_memory_mib` in the manifest. Phones have less memory. |
| stopped after a trap or resource limit | The mod crashed or ran too long in one call. It runs slower on iPhone (interpreter), so split up the work. |

Each new Vesper release can move to a newer Horizon (`ios-horizon-update.yml`). A wasm mod may then need a
rebuild with the newer tool, as on desktop.
