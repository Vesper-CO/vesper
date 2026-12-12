# Vesper for iOS

One app for Minecraft on iPhone and iPad, from the [Vesper](https://github.com/Vesper-CO/vesper)
launcher.

- **Bedrock**: find add-ons, texture packs, Vibrant Visuals packs, maps and skins on CurseForge,
  check them, and hand them to Minecraft with the share sheet. No JIT needed.
- **Java Edition**: being rebuilt. It will run on [Horizon](https://github.com/horizon-rust/horizon),
  Minecraft: Java Edition rewritten in Rust, which runs as normal app code: no Java runtime, no JIT,
  no StikDebug. Until then, the app's Java mode shows a placeholder.

Earlier versions (in [vesper-java](https://github.com/Vesper-CO/vesper-java)) ran Java Edition in a Java runtime, as a fork of
[Angel Aura Amethyst (iOS)](https://github.com/AngelAuraMC/Amethyst-iOS). That needed JIT, which
became impractical to get on current iOS, so that engine was removed. It is still in the git
history; see [NOTICE.md](NOTICE.md).

## Layout

- `Natives/main.m`, `AppDelegate.m`, `SceneDelegate.m`: a plain UIKit app.
- `Natives/vesper/VesperHomeViewController.m`: the home screen. It hosts the Vesper UI
  (`Natives/resources/vesper-ui`, from Vesper mobile) in a WKWebView with a native tab bar
  (Liquid Glass on iOS 26), and answers the page's commands (downloads, the library in
  `Documents/bedrock`, share sheet, Files).
- `Natives/vesper/VesperPacks.m`: reads Bedrock packs (`.mcpack`, `.mcaddon`, `.mcworld`, ...).
- `vesper-ui/bridge.js`: CurseForge search. The CurseForge key is written into
  `Natives/vesper/VesperSecrets.h` at build time (git-ignored), so it never reaches the page.
- App name **Vesper**, bundle id `xyz.playvesper.java`.

## Install (Windows + Sideloadly)

1. Download the `vesper-ios-ipa` artifact from the latest successful run of
   **Vesper iOS IPA** in the Actions tab and unzip it to get the `.ipa`.
2. In Sideloadly, plug in the phone, drop the `.ipa` in, sign in with your Apple ID and
   press **Start**. A free Apple ID signs the app for **7 days**; re-sideload it after that.
3. On the phone, trust your Apple ID under **Settings → General → VPN & Device Management**.

## Building

The CI workflow (`.github/workflows/ios-ipa.yml` at the repository root) is the reference. On a Mac with
Xcode, `cmake` and `ldid`, in this `ios` folder:

```sh
make package
```

The unsigned `.ipa` lands in `artifacts/`.

## License

GNU General Public License v3.0. See [LICENSE](LICENSE). If you distribute builds, you must
also make this source code available. Third-party components keep their own licenses, listed
in [NOTICE.md](NOTICE.md).
