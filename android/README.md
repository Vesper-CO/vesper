# Vesper for Android

Minecraft on Android phones and tablets, from the [Vesper](https://github.com/Vesper-CO/vesper) launcher.

- **Java Edition** (test builds): runs on [Horizon](https://github.com/horizon-rust/horizon), Minecraft: Java
  Edition rewritten in Rust, as native code in the app: the game needs no Java runtime. It draws with **Vulkan**,
  and with **OpenGL ES** where Vulkan doesn't work (or by choice, under Java › Graphics). It has touch controls you can
  rearrange (Java › Edit touch controls, or the pencil in the game's menus), and uses resources prepared from your own Minecraft: Java Edition, on the phone or on a computer. Sign in with Microsoft to play online
  as yourself (the same device-code sign-in as desktop and iOS Vesper), or play offline.
  Java › **Engine** switches to **Java**: Mojang's own game in a JVM on the phone, in the version you pick
  (releases or snapshots, like desktop Vesper's picker). It lists only the versions it can run: 1.18 and later,
  26.3 and 26.4 included (from 26.3-snapshot-4 the game opens its window with SDL3, which Vesper bridges too).
  Each version downloads from Mojang on the phone, into `files/minecraft`; the picker's Downloaded tab deletes
  one again, with the libraries and assets no other version uses. Under the version, **Mod loader** picks
  **Fabric** or **Quilt** (from their own servers), and Discover's **Mod library** finds mods, resource packs
  and shaders on **Modrinth** and **CurseForge** for that version and loader, with their required mods, into the
  current profile. Library lists them, to switch off, update or remove. **Mod packs** there are Modrinth's
  .mrpack packs for Fabric or Quilt on a release the phone runs: Get makes a profile for the pack with its
  Minecraft version and loader (downloaded if not there yet), its mods and its overrides, and picking that
  profile later brings its version and loader back.
- **Bedrock**: find add-ons, texture packs, maps and skins on CurseForge and hand them to Minecraft.

## Install

1. Download the `vesper-android-apk` artifact from the latest successful run of **Vesper Android APK** in the
   Actions tab (or `Vesper-<version>.apk` from a release) and unzip it to get the `.apk`.
2. Open it on the phone and allow installing from that app when Android asks. It needs a 64-bit phone
   (arm64-v8a) with Android 8.0 or later.

Builds signed with the repository's key (the `ANDROID_KEYSTORE_B64` secret) install over each other. A build
without it has a key of its own: uninstall Vesper first (copy your worlds out of the folder below before).

## Java Edition's files

Vesper keeps Horizon's folder in `Android/data/xyz.playvesper.android/files/Horizon`, which a computer sees over
USB:

- `resources`: the game's resources. In Vesper, Java › **Set up on this phone** makes them on the phone: signed
  in with the Microsoft account that owns the game, it downloads Minecraft from Mojang (about 600 MB) and runs
  Horizon's `horizon-prepare` with the Java 25 runtime that comes with the app (both only for preparing; the game
  doesn't use them). Java › **Get from computer** is faster: it receives them from desktop Vesper (Settings ›
  Phone › Send to phone). Or copy the contents of `%APPDATA%\Vesper\rust\prepared\<build>` (the folder with
  `horizon-resources.json`) here by hand.
- `game`: worlds (`saves`), `options.txt` and packs of the Default profile; `profiles/<id>`: the others.
- `logs`: `vesper-horizon.log` (Horizon's output), `java-latest.log` (the Java engine's) and the game's logs.
  Send them with a bug report.

The Java engine shares those profile folders (worlds, options) and keeps Mojang's files beside them in
`Android/data/xyz.playvesper.android/files/minecraft` (versions, libraries, assets), one download per version.
Mods go in the profile's `mods`, `resourcepacks` and `shaderpacks`; `vesper-mods.json` beside them says where
each came from.

## Layout

- `app/`: the Android app (Java; its one library is XZ for Java). `MainActivity` shows the launcher page (`assets/vesper-ui`, Vesper
  for iOS's page with `android.js` for its native calls, answered by `Launcher`). `GameActivity` is a
  NativeActivity in a process of its own (`:game`) that runs Horizon; `Controls` draws the touch controls in a
  window over it and sends their keys and mouse through `Horizon` (JNI); where they go comes from `TouchLayout`
  (`controls-layout.json`, edited in `ControlsEditor`, drawn with `ControlArt`). `ShareClient` is Get from computer;
  `Prepare` (run by the foreground service `PrepareService`) is Set up on this phone. The Java engine:
  `JavaEngine` (versions, downloads, deleting, Fabric and Quilt, the JVM's launch), `JavaMods` (the Modrinth and
  CurseForge mod library), `JavaPacks` (Modrinth mod packs) and `JavaGameActivity` (in `:game` too), with `JavaInput` turning the controls into
  GLFW input, or SDL3's for 26.3 and later; the classes under `net/kdt`, `org/lwjgl/glfw` and
  `com/oracle/dalvik` are the Java side libpojavexec's JNI expects, and `org/libsdl/app` is SDL3's own.
- `java/`: the Java engine's native side. `build_engine.py` stages Amethyst-Android's launch core
  (libpojavexec, libexithook) and androidnsbypass, built by Gradle's ndk-build with `Android.mk`, with
  `vesper_sdl.c` in libexithook (Android's SDL has one window; the game's hidden ones share it), and its
  prebuilt LWJGL, MobileGlues, OpenAL, SDL3 and SPIRV-Cross for Android, into `build/java-engine`.
- `horizon/`: Horizon for Android. `build.sh` fetches Horizon at the commit `../ios/horizon/build.sh` pins,
  rebrands it (`../ios/horizon/rebrand`), runs `prepare.py` and builds `vesper-horizon-android`
  (`libvesper_horizon.so`) for `aarch64-linux-android` with the NDK. It also builds `horizon-prepare` with
  `prepare_tool.py`'s changes (Java through Android's loader, no file locks) and `pack_tools.py` packs it with
  Java 25 and Horizon's exporter sources into `build/prepare-assets` (the app's `assets/prepare`).

## Building

The CI workflow (`.github/workflows/android-apk.yml` at the repository root) is the reference. On Linux or macOS
with the Android SDK and NDK, rustup's `aarch64-linux-android` target, Python 3, JDK 17 and Gradle 8.11:

```sh
bash horizon/build.sh
# The Java engine: Amethyst-Android and androidnsbypass at the commits the workflow pins.
python3 java/build_engine.py path/to/Amethyst-Android path/to/androidnsbypass build/java-engine arm64-v8a
mkdir -p app/src/main/jniLibs/arm64-v8a
cp build/horizon/libvesper_horizon.stripped.so app/src/main/jniLibs/arm64-v8a/libvesper_horizon.so
gradle assembleRelease
```

The APK is in `app/build/outputs/apk/release/`.

## License

GNU General Public License v3.0. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
