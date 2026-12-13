# Notice and credits

Vesper for iOS is released under the GNU General Public License v3.0 (see `LICENSE`).
Vesper is not made by, or endorsed by, Mojang or Microsoft. Minecraft is a trademark of Mojang AB.

## History

This app began in a separate repository, Vesper-CO/vesper-java (2026-12-11 to 2026-12-12, since
deleted; everything still in use moved here). There it was a modified version of
**Angel Aura Amethyst (iOS)**, <https://github.com/AngelAuraMC/Amethyst-iOS>, forked from upstream
commit `f98c4133c72d39e06ceac42b57cc4477c52105fc` (2026-10-04), which ran Minecraft: Java Edition
in a Java runtime. Those versions were rebranded as Vesper, then put the Vesper UI in front of
Amethyst's launcher. Vesper then removed that engine and every Amethyst source file, and moved the
app into this `ios` folder. The Amethyst code it was built on is available from the upstream
repository above, under the GPL-3.0, with its copyright belonging to AngelAuraMC,
PojavLauncherTeam and their contributors.

A few files here started as Amethyst's and were adapted, so they keep that copyright alongside
Vesper's: `Natives/Info.plist`, the entitlements files, the build files (`Makefile`,
`Natives/CMakeLists.txt`), `Natives/AppDelegate.h`, the compiled launch screen and asset catalog in
`Natives/resources/`, and the bundled UnzipKit framework (listed below).

Thank you to AngelAuraMC and Amethyst's contributors, and to
[PojavLauncher](https://github.com/PojavLauncherTeam) and zhuowei's
[Boardwalk](https://github.com/zhuowei/Boardwalk), which Amethyst is based on.

## Third-party components and their licenses

- **Native mods from Horizon's mod library** that the build compiles into the game
  (`horizon/native_mods.py`): each one's package, with its source, license and notices, is in the app at
  `Vesper.app/horizon-native-mods/<id>/`, and `index.json` there lists each mod's license. Only licenses a
  GPL-3.0 app may carry are taken.

- [UnzipKit](https://github.com/abbeycode/UnzipKit) (prebuilt framework and headers):
  [BSD-2 License](https://github.com/abbeycode/UnzipKit/blob/master/LICENSE).
- [Horizon](https://github.com/horizon-rust/horizon) (Minecraft: Java Edition rewritten in Rust),
  built from source by `horizon/build.sh` at a pinned commit and linked statically:
  [LGPL-3.0-or-later](https://github.com/horizon-rust/horizon/blob/main/LICENSE) (some older parts MIT),
  with its own third-party components listed in its `THIRD_PARTY_NOTICES.md`. Vesper's changes to it
  are in `horizon/prepare.py`; this repository holds everything needed to rebuild and relink it.
- [winit](https://github.com/rust-windowing/winit) 0.30.13 (Apache-2.0), part of Horizon's build,
  with two iOS changes made by `horizon/prepare.py`.

## Vesper assets

The app icon is Vesper's own moon-and-star logo, from the Vesper launcher repository.
