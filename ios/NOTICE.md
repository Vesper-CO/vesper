# Notice and credits

Vesper for iOS is released under the GNU General Public License v3.0 (see `LICENSE`).
Vesper is not made by, or endorsed by, Mojang or Microsoft. Minecraft is a trademark of Mojang AB.

## History

This app came from <https://github.com/Vesper-CO/vesper-java>. Up to commit `f56d44d` there, it was a modified version of **Angel Aura Amethyst (iOS)**,
<https://github.com/AngelAuraMC/Amethyst-iOS>, forked from upstream commit
`f98c4133c72d39e06ceac42b57cc4477c52105fc` (2026-10-04), which ran Minecraft: Java Edition in a
Java runtime. The next commit removed that engine and every Amethyst source file. The earlier
code stays in the git history under the GPL-3.0, with its copyright belonging to AngelAuraMC,
PojavLauncherTeam and their contributors. Thank you to them, and to
[PojavLauncher](https://github.com/PojavLauncherTeam) and zhuowei's
[Boardwalk](https://github.com/zhuowei/Boardwalk), which Amethyst is based on.

## Third-party components and their licenses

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
