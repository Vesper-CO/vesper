# Vesper

A small, fast Minecraft launcher for Windows, macOS, Linux, and now iPhone and iPad. Built with Tauri (Rust + a web UI).

Website: https://playvesper.xyz · Discord: https://discord.gg/FpHGhHCwgU

## Features

- Vanilla, Fabric, Quilt, Forge and NeoForge instances, plus **Rust** (Minecraft rewritten in Rust, see below)
- Mod Library with Modrinth and CurseForge built in, and switches to turn installed mods on and off
- **Bedrock Edition** instances on Windows: start the Bedrock you own, and install add-ons, texture packs, maps and skins from CurseForge
- In-game HUD (FPS, CPS, keystrokes and more) with a drag-and-drop editor, on every Java version and on Rust
- Discord status that shows what you're playing
- Dark, light and Christmas themes, favourite instances, and a collapsible menu (Ctrl+B)
- Updates itself, and shows what changed in each version under "What's new"

## Download

Get the newest version from [the releases page](https://github.com/Vesper-CO/vesper/releases/latest), or use the Download button on the website, which picks the right file for you:

| System | File |
| --- | --- |
| Windows 10/11, 64-bit | `Vesper-Setup.exe` |
| macOS 11+, Apple silicon and Intel | `Vesper-macOS.dmg` (not notarised yet: the first time, right-click Vesper and choose Open) |
| Linux, 64-bit | `Vesper-linux-x86_64.AppImage` (make it executable and run it), or `Vesper-linux-amd64.deb` |
| iPhone and iPad | `Vesper-x.y.z.ipa` (install it with Sideloadly, AltStore or a similar tool) |

Every desktop install except the .deb updates itself. The iOS app can't update itself, so it tells you when a new version is out.

## Rust mode

Besides Java, Vesper can run **Minecraft rewritten in Rust**: pick **Rust** as the loader when you create an instance. It's built from the open-source [Horizon](https://github.com/horizon-rust/horizon) project (MIT license, Copyright (c) 2026 Ludovic Marie and the Horizon contributors), renamed to Vesper by the [vesper-rust](https://github.com/Vesper-CO/vesper-rust) build repo.

- Vesper bundles none of it. On first Play it downloads the build (Vesper's own from GitHub, with Horizon's builds on GitHub, GitLab and Horizon's download server as backups) and checks its checksum before installing.
- Nothing is sent to Horizon's servers: the "playing now" ping, the cosmetics service and Discord presence are switched off.
- The build has no Minecraft code or assets in it. Vesper downloads the Minecraft files from Mojang for your signed-in account (you must own Java Edition), and the game prepares itself from them. The first launch takes a few minutes.
- Mods come from Horizon's mod library (300+ projects).
- Needs a graphics card with Vulkan, Metal or DirectX 12. No Java is used.

## iPhone and iPad

Vesper for iOS plays Bedrock packs from CurseForge, and Minecraft: Java Edition through Vesper Rust with touch controls. It has Horizon's native mods and Vesper's own mods made for touch screens (pinch to zoom, minimap, effect timers, auto sprint and more).

To play Java on iOS, use **Send to iPhone** in the desktop app (Settings › iPhone). It sends the game files Vesper prepared from your own Minecraft to your phone over Wi-Fi, checked with a code.

## Building

You need Node.js and Rust.

```
npm install
npm run dev     # run Vesper in development
npm run build   # build an installer for your system
```

The [Platforms](.github/workflows/platforms.yml) workflow builds Vesper for every system on each push, and the [iOS](.github/workflows/ios-ipa.yml) workflow builds the .ipa.

## Contributing

Want to port a mod, fix something or suggest an idea? See [CONTRIBUTING.md](CONTRIBUTING.md).

## Legal

- Minecraft, its assets and libraries belong to Mojang/Microsoft. Vesper never bundles or redistributes them: everything is downloaded from Mojang's servers onto your device, and you must own Minecraft: Java Edition. There is no offline or cracked mode.
- Vesper follows Mojang's [Commercial Usage Guidelines](https://www.minecraft.net/en-us/usage-guidelines) and isn't affiliated with or endorsed by Mojang or Microsoft.
- Voice chat in the iPhone and Android apps is based on [Horizon Voice Chat](https://github.com/Nirokx/horizon-voice-chat) by Nirokx (MIT license), an unofficial client for [Simple Voice Chat](https://modrinth.com/plugin/simple-voice-chat).
- Modrinth and CurseForge content keeps its authors' licenses. Files whose authors don't allow downloads from other apps are not downloaded.
- Forge and NeoForge installers are downloaded from their official Maven servers and run locally.

## AI

AI is used as a tool in the creation of Vesper.

## License

Vesper's source is published so you can read it and help improve it, but it isn't open source: see [LICENSE](LICENSE). You may build it for your own use and send changes as pull requests. You may not share changed or rebranded copies, or remove the Minecraft account and ownership check. The iOS and Android apps (`ios/`, `android/`) are under the GPL-3.0. Under every license, the Vesper name and logo are Vesper-CO's.
