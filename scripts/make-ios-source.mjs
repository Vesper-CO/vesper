// Writes apps.json, the Vesper repo ("source") that iPhone signing apps read (AltStore, SideStore, Feather, KSign
// and others that take AltStore sources), from the releases that carry a Vesper-<version>.ipa:
//   node scripts/make-ios-source.mjs <output file>
// The release puts it at releases/latest/download/apps.json, the one link people add. AltStore refuses an app whose
// permissions differ from the .ipa's, so they are read from the files the .ipa is built with.
import { readFileSync, writeFileSync } from 'node:fs';
import { CHANGELOG } from '../src/js/changelog.js';

const REPO = 'Vesper-CO/vesper';
const KEEP = 10;
const out = process.argv[2] || 'apps.json';
const read = (p) => readFileSync(new URL(`../${p}`, import.meta.url), 'utf8');

const headers = { Accept: 'application/vnd.github+json', 'User-Agent': 'vesper-release' };
if (process.env.GH_TOKEN) headers.Authorization = `Bearer ${process.env.GH_TOKEN}`;
const res = await fetch(`https://api.github.com/repos/${REPO}/releases?per_page=40`, { headers });
if (!res.ok) throw new Error(`GitHub answered ${res.status}`);

const plist = read('ios/Natives/Info.plist');
const text = (key) => plist.match(new RegExp(`<key>${key}</key>\\s*<string>([^<]*)</string>`))?.[1];
const privacy = Object.fromEntries([...plist.matchAll(/<key>(NS\w+UsageDescription)<\/key>\s*<string>([^<]*)<\/string>/g)].map((m) => [m[1], m[2]]));
// The signing app sets these two itself.
const own = new Set(['application-identifier', 'com.apple.developer.team-identifier']);
const entitlements = [...read('ios/entitlements.sideload.xml').matchAll(/<key>([^<]+)<\/key>/g)].map((m) => m[1]).filter((k) => !own.has(k));
const minOSVersion = text('MinimumOSVersion');
if (!minOSVersion || !entitlements.length) throw new Error('Info.plist or the entitlements could not be read');

const order = (v) => v.split('.').map(Number);
const newer = (a, b) => { const [x, y] = [order(a), order(b)]; for (let i = 0; i < 4; i++) if ((x[i] || 0) !== (y[i] || 0)) return (y[i] || 0) - (x[i] || 0); return 0; };
// What's new, from the app's own changelog: its lines about phones, or all of them.
const news = (v) => {
  const e = CHANGELOG.find((x) => x.version === v);
  if (!e) return `Vesper ${v}`;
  const phone = e.items.filter((i) => /iPhone|iPad/.test(i));
  return [e.title, ...(phone.length ? phone : e.items).map((i) => `• ${i}`)].join('\n');
};

const versions = (await res.json())
  .filter((r) => !r.draft && !r.prerelease)
  .flatMap((r) => r.assets.map((a) => ({ a, v: a.name.match(/^Vesper-(\d+(?:\.\d+)*)\.ipa$/)?.[1] })).filter((x) => x.v))
  .sort((x, y) => newer(x.v, y.v))
  .filter((x, i, all) => i === 0 || all[i - 1].v !== x.v)
  .slice(0, KEEP)
  .map(({ a, v }) => ({
    version: v, buildVersion: v, date: a.created_at, localizedDescription: news(v),
    downloadURL: a.browser_download_url, size: a.size,
    ...(a.digest?.startsWith('sha256:') ? { sha256: a.digest.slice(7) } : {}), minOSVersion,
  }));
if (!versions.length) throw new Error('No release carries an .ipa');

const icon = `https://raw.githubusercontent.com/${REPO}/main/src-tauri/icons/icon.png`;
const now = versions[0];
const source = {
  name: 'Vesper', identifier: 'xyz.playvesper.source', subtitle: 'Minecraft on iPhone and iPad',
  website: 'https://playvesper.xyz', iconURL: icon, tintColor: '#8B7CF6',
  apps: [{
    name: 'Vesper', bundleIdentifier: 'xyz.playvesper.java', developerName: 'Vesper', subtitle: 'Minecraft on iPhone and iPad',
    localizedDescription: 'Vesper is a free Minecraft launcher. Java Edition needs your own Minecraft account. Not affiliated with Mojang or Microsoft.\n\nInstall updates over the app you have, with the same signing app and Apple ID or certificate, so your worlds stay.',
    iconURL: icon, tintColor: '#8B7CF6', category: 'games', versions, appPermissions: { entitlements, privacy },
    // Older signing apps read the newest version from here.
    version: now.version, versionDate: now.date, versionDescription: now.localizedDescription, downloadURL: now.downloadURL, size: now.size,
  }],
  news: [],
};
writeFileSync(out, JSON.stringify(source, null, 2) + '\n');
console.log(`${out}: ${versions.map((v) => v.version).join(', ')}`);
