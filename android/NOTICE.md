# Notice and credits

Vesper for Android is released under the GNU General Public License v3.0 (see `LICENSE`).
Vesper is not made by, or endorsed by, Mojang or Microsoft. Minecraft is a trademark of Mojang AB.

The launcher page (`app/src/main/assets/vesper-ui`) and the touch controls' layout and art come from Vesper for
iOS (`../ios`), under the same license.

## Third-party components and their licenses

- [Horizon](https://github.com/horizon-rust/horizon) (Minecraft: Java Edition rewritten in Rust, by Ludovic
  Marie and the Horizon contributors), built from source by `horizon/build.sh` at the commit Vesper for iOS pins
  and linked into `libvesper_horizon.so`:
  [LGPL-3.0-or-later](https://github.com/horizon-rust/horizon/blob/main/LICENSE) (some older parts MIT), with its
  own third-party components listed in its `THIRD_PARTY_NOTICES.md`. Vesper's changes to it are in
  `horizon/prepare.py` and the rebrand in `../ios/horizon/rebrand`; this repository holds everything needed to
  rebuild and relink it.
- [winit](https://github.com/rust-windowing/winit) 0.30.13 (Apache-2.0) and
  [android-activity](https://github.com/rust-mobile/android-activity) (MIT or Apache-2.0), part of Horizon's
  build; `horizon/prepare.py` adds the touch controls' input to winit's Android backend (`horizon/winit-vesper.rs`).
- Horizon's `horizon-prepare` (LGPL-3.0-or-later), built for Android by `horizon/build.sh` with the changes in
  `horizon/prepare_tool.py`, and Horizon's exporter sources (`mods/horizon/src/test/java`), in
  `assets/prepare/<abi>/tools.tar.xz` for Set up on this phone (`horizon/pack_tools.py`).
- Java 25 for Android: [OpenJDK](https://openjdk.org) as built for Android by
  [AngelAuraMC/angelauramc-openjdk-build](https://github.com/AngelAuraMC/angelauramc-openjdk-build) (its
  `download_jre25` release, pinned by SHA-256 in `horizon/pack_tools.py`), in the same archive:
  GPL-2.0 with the Classpath Exception; its `legal/` folder with every module's license comes with it. The source
  is OpenJDK's with that repository's build scripts and patches.
- The Android NDK's `libc++_shared.so` (LLVM libc++, Apache-2.0 with LLVM exceptions), which that Java needs.
- [XZ for Java](https://tukaani.org/xz/java.html) (`org.tukaani:xz`, 0BSD), which unpacks that archive.

No Minecraft code or assets are in this app. Java Edition's resources are prepared from the player's own copy of
Minecraft: Java Edition: on the phone (Set up on this phone downloads it from Mojang for the signed-in account
that owns it), or by Vesper on their computer.

## Vesper assets

The app icon is Vesper's own moon-and-star logo, from the Vesper launcher repository.
