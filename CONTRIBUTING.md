# Contributing to Vesper

Mod ports, bug fixes and ideas are welcome. For a bug or an idea, open an
[issue](https://github.com/Vesper-CO/vesper/issues). For a big change, open one first too, so nobody does work that
can't be merged.

## Mod ports

A Java mod can't be copied into Vesper Rust. A port is the mod written again in Rust, with the mod tools of
[Horizon](https://github.com/horizon-rust/horizon), the game Vesper Rust is built on. Where you send it depends on who
it's for:

| Your mod is for | Send it to |
|---|---|
| Everyone on PC, and iPhone where it can run there | Horizon's mod library |
| Touch screens, built into Vesper for iPhone | This repository |
| Players adding the file themselves, on PC, iPhone or Android | Anywhere you like, as a wasm mod |

### Before you start

- **The original mod's license must allow a port.** If it doesn't, or it has no license, ask its author first. Credit
  the author and link the original either way.
- No Minecraft code, textures, sounds or other files of Mojang's.
- Nothing that gets around signing in or owning the game.

### Horizon's mod library

Vesper on PC shows the mods in this library.

1. Write the mod. Start with Horizon's guide to
   [native mods](https://github.com/horizon-rust/horizon/blob/main/docs/modding/src/how-to/native-mods.md); the
   [other guides](https://github.com/horizon-rust/horizon/tree/main/docs/modding/src/how-to) are beside it.
2. Put its source in a public GitHub repository of your own, and attach the built mod to a release there.
3. Open a pull request on [horizon-mods](https://github.com/horizon-rust/horizon-mods), as Horizon's
   [publishing guide](https://github.com/horizon-rust/horizon/blob/main/docs/modding/src/how-to/publish.md) describes.
   Horizon's maintainers review it, not Vesper's.

iPhones can't build mods, so each Vesper for iPhone build picks mods from the library and compiles them in. Yours can be
one of them if:

- it's made for the game version Vesper uses
- its license can go in a GPL-3.0 app: MIT, Apache-2.0, MPL-2.0, LGPL and GPL-3.0 can; AGPL, GPL-2.0-only and
  non-commercial ones can't
- it uses only the mod API: no game patches, no build script, no extra dependencies

### Built into Vesper for iPhone

This is for small mods that help on a touch screen, such as Zoom, Minimap and Coordinates. They live in
[`ios/horizon/vesper-mods`](ios/horizon/vesper-mods).

1. Fork this repository. The [license](LICENSE) allows a fork made to open a pull request.
2. Copy the folder of a mod that's close to yours, such as
   [`vesper_coords`](ios/horizon/vesper-mods/vesper_coords), and give it a new name.
3. Change the name and description in `Cargo.toml`, the id, name, description and author in `horizon-mod.toml`, and
   the code in `src/lib.rs`. Leave the `horizon` and `mixins` lines alone: the build fills them in. There's no list to
   add the mod to.
4. Open a pull request. Say what the mod does, which mod it's a port of, and that mod's license. A screenshot helps.

Mods in this folder are under GPL-3.0-or-later, like the rest of Vesper for iOS. They're off until the player turns them
on.

The pull request builds the app, once a maintainer allows it to run. The .ipa is then under the build's artifacts as
`vesper-ios-ipa`, so you can try the mod on an iPhone. If your mod isn't in the app's Library, it didn't compile: the
build's log says why.

### Wasm mods

A wasm mod is one `.hmod` file that players add themselves, on phones too. See
[Making your own mod for Vesper on iPhone](ios/horizon/WASM-MODS.md).

## Other changes

1. Fork this repository and make a branch.
2. Keep a pull request to one thing, and say how you tested it.
3. Building the desktop app is in the [README](README.md#building); [`ios/`](ios) and [`android/`](android) have their
   own notes.

## License

By sending a pull request you agree to section 1c of the [license](LICENSE): Vesper-CO may use, change and release your
work. Changes in `ios/` and `android/` are under GPL-3.0.
