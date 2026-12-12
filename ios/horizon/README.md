# Horizon in Vesper for iOS

Java Edition in the iOS app runs on [Horizon](https://github.com/horizon-rust/horizon), Minecraft: Java Edition
rewritten in Rust. It's linked into the app as a static library, so it runs as normal app code: no JIT, no Java.

- `build.sh` fetches Horizon at a pinned commit (the one desktop Vesper's nightly plays, so resources prepared
  on a computer fit), runs `prepare.py` on it, and builds `vesper-horizon` for `aarch64-apple-ios` into
  `ios/build/horizon/` (`libvesper_horizon.a`, plus `link-flags.txt` for the app's link). `make horizon` runs it.
- `prepare.py` keeps Horizon's desktop-only code off iOS and patches winit so Horizon's window attaches to the
  app's running UIKit (and its scene) instead of starting UIKit itself.
- `vesper-horizon/` is the library: `vesper_horizon_main()` moves the main thread onto a 136 MiB stack (Horizon
  needs it; iOS gives the main thread 1 MiB) and runs the game.
- `Natives/vesper/VesperHorizon.m` is the app side: the game's folders in Documents/Horizon, its arguments and
  environment (no heartbeat, cosmetics or Discord, as on desktop), and the start.

The game's resources are prepared from the player's own Minecraft: Java Edition on a computer (desktop Vesper's
Rust edition) and copied to Files › On My iPhone › Vesper › Horizon › resources. Touch controls
(`Natives/vesper/VesperHorizonControls.m`) send keyboard and mouse input through `winit-vesper.rs`, which
prepare.py adds to winit. Not yet: Microsoft sign-in (the game plays offline), preparing on the phone.
