// Builds latest.json, the file Vesper's updater reads, from the signed builds the release jobs collected in one
// folder under fixed names (see .github/workflows/release.yml):
//   Vesper-windows-x64-setup.exe (+ .sig)   the NSIS installer the Windows updater runs
//   Vesper-linux-x86_64.AppImage (+ .sig)   the AppImage the Linux updater replaces itself with
//   Vesper-macOS.app.tar.gz (+ .sig)        the universal app the macOS updater unpacks (Apple silicon and Intel)
//   Vesper-native-windows-x64.exe (+ .sig)  the app without WebView2 (native/), under its own platform name, which
//                                           the launcher's updater ignores
// Usage: node scripts/make-latest-json.mjs <tag> <owner/repo> <dist folder> [notes]
// Writes <dist folder>/latest.json. A platform whose build is missing is left out (and named), so one failed
// build does not stop the others from updating; Windows, which every install so far runs, is required.
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';

const [tag, repo, dist, notes = ''] = process.argv.slice(2);
const fail = (m) => { console.error(`::error::${m}`); process.exit(1); };
if (!tag || !repo || !dist) fail('usage: make-latest-json.mjs <tag> <owner/repo> <dist folder> [notes]');

const conf = JSON.parse(readFileSync('src-tauri/tauri.conf.json', 'utf8'));
const version = conf.version;
if (tag.replace(/^v/, '') !== version) {
  fail(`The tag ${tag} does not match the version ${version} in src-tauri/tauri.conf.json. Bump the version there (and in Cargo.toml and package.json), then tag again.`);
}

const updaters = [
  { file: 'Vesper-windows-x64-setup.exe', platforms: ['windows-x86_64'], required: true },
  { file: 'Vesper-linux-x86_64.AppImage', platforms: ['linux-x86_64'] },
  { file: 'Vesper-macOS.app.tar.gz', platforms: ['darwin-aarch64', 'darwin-x86_64'] },
  { file: 'Vesper-native-windows-x64.exe', platforms: ['native-windows-x86_64'] },
];

const platforms = {};
for (const u of updaters) {
  const path = join(dist, u.file);
  const sigPath = `${path}.sig`;
  if (!existsSync(path) || !existsSync(sigPath)) {
    if (u.required) fail(`${u.file} or its .sig is missing from ${dist}: the build was not made or not signed. Set the TAURI_SIGNING_PRIVATE_KEY secret (the full text of your vesper.key file).`);
    console.log(`::warning::${u.file} is missing, so ${u.platforms.join(' and ')} will not be offered this update.`);
    continue;
  }
  const signature = readFileSync(sigPath, 'utf8').trim();
  if (!signature) fail(`${u.file}.sig is empty.`);
  for (const p of u.platforms) {
    platforms[p] = { signature, url: `https://github.com/${repo}/releases/download/${tag}/${encodeURIComponent(u.file)}` };
  }
}

const latest = {
  version,
  notes: notes || `Vesper ${tag}`,
  pub_date: new Date().toISOString().replace(/\.\d+Z$/, 'Z'),
  platforms,
};
writeFileSync(join(dist, 'latest.json'), JSON.stringify(latest, null, 2) + '\n');
console.log(`latest.json for ${version}: ${Object.keys(platforms).join(', ')}`);
