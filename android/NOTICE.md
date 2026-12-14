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

The Java engine (Java › Engine › Java), staged by `java/build_engine.py` from pinned commits:

- [Amethyst-Android](https://github.com/AngelAuraMC/Amethyst-Android) (a PojavLauncher fork,
  [LGPL-3.0](https://github.com/AngelAuraMC/Amethyst-Android/blob/v3_openjdk/LICENSE)): its launch core in
  `app_pojavlauncher/src/main/jni` (the JVM launcher, the EGL context bridges, the GLFW input bridge, its hooks),
  built into `libpojavexec.so` and `libexithook.so` (with one change, made by `build_engine.py`: its dlsym hook
  finds SDL3 in the app's folder and hands SDL_CreateWindow and SDL_DestroyWindow to Vesper's `vesper_sdl.c`);
  Vesper's Java classes under `net/kdt`, `org/lwjgl/glfw` and `com/oracle/dalvik` are written to the same JNI
  interface. Built from source here, so it can be rebuilt and relinked.
- SDL3's Android Java classes (`org/libsdl/app`, [zlib](https://www.libsdl.org/license.php)), as Amethyst-Android
  carries them, with Amethyst's launcher calls pointed at Vesper's `CallbackBridge`.
- [androidnsbypass](https://github.com/alexytomi/androidnsbypass) (MIT and BSD-2-Clause), built into
  `libandroidnsbypass.so`.
- [bytehook](https://github.com/bytedance/bhook) and shadowhook (ByteDance, MIT), from Maven Central.
- From Amethyst's prebuilt libraries: [LWJGL](https://www.lwjgl.org) 3.3.3 and 3.4.1 for Android
  (BSD-3-Clause, with their bundled FreeType (FTL), shaderc and VMA (Apache-2.0/MIT)) and its GLFW for Android;
  [MobileGlues](https://github.com/MobileGL-Dev/MobileGlues) (LGPL-2.1); [OpenAL Soft](https://openal-soft.org)
  (LGPL-2.0-or-later); [SDL](https://libsdl.org) 3 (zlib); [SPIRV-Cross](https://github.com/KhronosGroup/SPIRV-Cross)
  (Apache-2.0).

No Minecraft code or assets are in this app. Java Edition's resources are prepared from the player's own copy of
Minecraft: Java Edition: on the phone (Set up on this phone downloads it from Mojang for the signed-in account
that owns it), or by Vesper on their computer. The Java engine downloads each version's game, libraries and assets
from Mojang on the phone. Fabric and Quilt come from their own servers, and mods, resource packs and shaders
from Modrinth and CurseForge, each under its author's license, when the player installs them.

## Vesper assets

The app icon is Vesper's own moon-and-star logo, from the Vesper launcher repository.
