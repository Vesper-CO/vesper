// What changed in each Vesper release, newest first, in plain words for players. Dates are when the
// release was published on GitHub. Add an entry with every release (one newer than the running app shows as "Coming next").
export const CHANGELOG = [
  {
    version: '1.0.5', date: '2026-12-13',
    title: 'Vesper on iPhone and iPad',
    items: [
      'Vesper for iOS 1.0.0 is out: Bedrock packs from CurseForge, and Minecraft: Java Edition 26.3 through Vesper Rust, with touch controls in the style of phone Minecraft. Get the .ipa from the website or the release, and install it with Sideloadly, AltStore or a similar tool.',
      'Send to iPhone (Settings › iPhone): send the Rust game files Vesper prepared from your own Minecraft to Vesper on your iPhone or iPad over Wi-Fi, checked with a code.',
      'On iPhone: native mods from Horizon’s library built in, Vesper’s own mods made for touch screens (auto sprint, coordinates, hotbar refill and more), game profiles, and settings tuned to your device.',
    ],
  },
  {
    version: '1.0.4', date: '2026-12-12',
    title: 'Minecraft’s own font',
    items: [
      'The in-game HUD uses Minecraft’s own font on Java versions, read from your game, with sharp pixels and the game’s spacing.',
      'The + menu on Instances uses the same colour as Play, and its labels show above the cards instead of behind them.',
    ],
  },
  {
    version: '1.0.3', date: '2026-12-12',
    title: 'A smoother Vesper',
    items: [
      'The menu on the left collapses to icons: use the button at its top, or press Ctrl+B. Vesper remembers your choice.',
      'Cards no longer jump when you hover over them. They lift and tilt smoothly instead.',
      'New animations: confetti when an install finishes or a new instance is made, check marks, and text that changes softly.',
      'Pick your instance on Home from a menu that opens out of the button.',
      'Mark instances as favourites with the heart. Favourites come first.',
      'Clear a search with one click, and see what changed in every update right here.',
    ],
  },
  {
    version: '1.0.2', date: '2026-12-10',
    title: 'Horizon is back on GitHub',
    items: [
      'Rust instances download Horizon from GitHub again, with GitLab and Horizon’s own download server as backups.',
      'Horizon’s mod library comes from GitHub too, with more than 300 projects.',
    ],
  },
  {
    version: '1.0.1', date: '2026-12-10',
    title: 'Rust on every system',
    items: [
      'Rust instances on macOS and Linux use Horizon’s own signed build for that system.',
      'Rust downloads try Horizon’s download server when GitLab has no build, and retry after a dropped connection.',
      'The Rust client shows Vesper’s real version, and the HUD editor button is back in its pause menu.',
    ],
  },
  {
    version: '1.0.0', date: '2026-12-09',
    title: 'Vesper for macOS and Linux',
    items: [
      'Vesper now runs on macOS (Apple silicon and Intel) and 64-bit Linux, as well as Windows.',
      'New releases are announced in the Vesper Discord.',
    ],
  },
  { version: '0.6.4', date: '2026-12-09', title: 'Mod fixes', items: ['Fixed Horizon mod icons, downloads, and mods that come in several files.'] },
  { version: '0.6.3', date: '2026-12-08', title: 'Horizon moved', items: ['Rust instances fetch Horizon from its new home on GitLab.'] },
  { version: '0.6.2', date: '2026-11-17', title: 'CurseForge just works', items: ['CurseForge no longer needs an API key in Settings, and its downloads are fixed.'] },
  { version: '0.6.1', date: '2026-11-17', title: 'Small fixes', items: ['Small fixes to the menu and the look of the app.'] },
  {
    version: '0.6.0', date: '2026-11-16',
    title: 'CurseForge',
    items: ['The Mod Library searches CurseForge as well as Modrinth.', 'Fixes for Rust instances.'],
  },
  {
    version: '0.5.4', date: '2026-11-16',
    title: 'More Horizon mods',
    items: ['Many more mods from Horizon’s library for Rust instances.', 'A Community button that opens the Vesper Discord.'],
  },
  { version: '0.5.3', date: '2026-11-15', title: 'HUD fixes', items: ['Fixed glitches in the in-game HUD.'] },
  { version: '0.5.2', date: '2026-11-15', title: 'Text fix', items: ['Fixed a glitch in how HUD text was drawn.'] },
  { version: '0.5.1', date: '2026-11-14', title: 'Drag the HUD', items: ['Drag HUD parts where you want them.', 'Sharper, less pixelated HUD.'] },
  { version: '0.5.0', date: '2026-11-14', title: 'HUD editor for Rust', items: ['Edit the in-game HUD for Rust instances too.', 'A cleaner HUD editor.'] },
  {
    version: '0.4.0', date: '2026-11-13',
    title: 'HUD editor and Christmas',
    items: ['An in-game HUD editor: style your FPS, CPS, keystrokes and more.', 'A Christmas theme with snow, red and green, for dark and light.'],
  },
  { version: '0.3.3', date: '2026-11-13', title: 'HUD fix', items: ['Fixed the in-game HUD.'] },
  { version: '0.3.2', date: '2026-11-13', title: 'Quick fixes', items: ['Quick fixes, and the first in-game HUD for Rust instances.'] },
  { version: '0.3.1', date: '2026-11-11', title: 'HUD everywhere', items: ['The in-game HUD works on every Minecraft version.'] },
  {
    version: '0.3.0', date: '2026-11-11',
    title: 'Faster, with a HUD',
    items: ['A first in-game HUD with FPS and more.', 'Optimizations so Minecraft starts and runs better.'],
  },
  { version: '0.2.6', date: '2026-11-10', title: 'Light mode fixes', items: ['Fixes for the light theme.'] },
  { version: '0.2.5-fix', date: '2026-11-10', title: 'Transition fix', items: ['Fixed a page transition.'] },
  { version: '0.2.5', date: '2026-11-10', title: 'New light mode', items: ['A new light theme.', 'A fixed logo, and a new look for the website.'] },
  { version: '0.2.4', date: '2026-11-10', title: 'Mod switches', items: ['Switch installed mods on and off.', 'Discord status fixes and a new icon.'] },
  { version: '0.2.3', date: '2026-11-09', title: 'Discord status', items: ['Show what you are playing on Discord.', 'Fixes for mods, versions and Rust instances.'] },
  { version: '0.2.2', date: '2026-11-09', title: 'Instance fix', items: ['A fix for instances.'] },
  { version: '0.2.1', date: '2026-11-08', title: 'Rust mods', items: ['Mods for Rust instances.', 'Fixes for Rust instances.'] },
  { version: '0.2.0', date: '2026-11-08', title: 'Vesper’s own Rust build', items: ['Rust instances use Vesper’s own build of the Rust client.', 'Fixes.'] },
  { version: '0.1.3-fix', date: '2026-11-08', title: 'Update fix', items: ['Fixed automatic updates.'] },
  { version: '0.1.3', date: '2026-11-07', title: 'Minecraft in Rust', items: ['Play Minecraft rewritten in Rust, with no Java: choose the Rust loader.'] },
  { version: '0.1.2-fix', date: '2026-11-07', title: 'Installer fixes', items: ['Fixes for the new installer.'] },
  { version: '0.1.2', date: '2026-11-07', title: 'An installer', items: ['Vesper comes with an installer.', 'An animated background, many bug fixes and optimizations.'] },
  { version: '0.1.1', date: '2026-11-07', title: 'Fixes', items: ['Fixed errors in the app’s page.'] },
  { version: '0.1.0-alpha.1', date: '2026-11-06', title: 'Alpha', items: ['An early alpha build.'] },
  { version: '0.1.0', date: '2026-11-06', title: 'The first Vesper', items: ['The first release of Vesper: an early beta with limited features. Expect bugs!'] },
];
