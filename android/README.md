# Vesper for Android

Minecraft on Android phones and tablets, from the [Vesper](https://github.com/Vesper-CO/vesper) launcher.

- **Java Edition** (test builds): runs on [Horizon](https://github.com/horizon-rust/horizon), Minecraft: Java
  Edition rewritten in Rust, as native code in the app: the game needs no Java runtime. It draws with **Vulkan**,
  and with **OpenGL ES** where Vulkan doesn't work (or by choice, under Java › Graphics). It has touch controls,
  and uses resources prepared from your own Minecraft: Java Edition, on the phone or on a computer. Sign in with Microsoft to play online
  as yourself (the same device-code sign-in as desktop and iOS Vesper), or play offline.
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
- `logs`: `vesper-horizon.log` (Horizon's output) and the game's logs. Send them with a bug report.

## Layout

- `app/`: the Android app (Java; its one library is XZ for Java). `MainActivity` shows the launcher page (`assets/vesper-ui`, Vesper
  for iOS's page with `android.js` for its native calls, answered by `Launcher`). `GameActivity` is a
  NativeActivity in a process of its own (`:game`) that runs Horizon; `Controls` draws the touch controls in a
  window over it and sends their keys and mouse through `Horizon` (JNI). `ShareClient` is Get from computer;
  `Prepare` (run by the foreground service `PrepareService`) is Set up on this phone.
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
mkdir -p app/src/main/jniLibs/arm64-v8a
cp build/horizon/libvesper_horizon.stripped.so app/src/main/jniLibs/arm64-v8a/libvesper_horizon.so
gradle assembleRelease
```

The APK is in `app/build/outputs/apk/release/`.

## License

GNU General Public License v3.0. See [LICENSE](LICENSE) and [NOTICE.md](NOTICE.md).
