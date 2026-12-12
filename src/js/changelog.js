// What changed in each Vesper release, newest first, in plain words for players.
// Add an entry here with every release (an entry newer than the running app shows as "Coming next").
export const CHANGELOG = [
  {
    version: '1.0.3', date: '',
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
    version: '1.0.1', date: '2026-12-09',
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
  {
    version: '0.6.4', date: '2026-12-09',
    title: 'Mod fixes',
    items: ['Fixed Horizon mod icons, downloads, and mods that come in several files.'],
  },
  {
    version: '0.6.3', date: '2026-12-07',
    title: 'Horizon moved',
    items: ['Rust instances fetch Horizon from its new home on GitLab.'],
  },
  {
    version: '0.6.0', date: '2026-11-16',
    title: 'CurseForge',
    items: ['The Mod Library searches CurseForge as well as Modrinth.', 'Fixes for Rust instances and CurseForge downloads (0.6.1 and 0.6.2).'],
  },
  {
    version: '0.5.4', date: '2026-11-16',
    title: 'More mods',
    items: ['More mods in the library, and a Community button that opens the Vesper Discord.'],
  },
  {
    version: '0.5.0', date: '2026-11-14',
    title: 'HUD editor',
    items: ['Edit the in-game HUD for Rust instances too.', 'Drag HUD parts where you want them, with sharper text and fewer glitches (0.5.1 to 0.5.3).'],
  },
];
