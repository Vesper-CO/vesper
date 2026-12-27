import { invoke } from './api.js';

export const S = {
  view: 'home',
  instances: [],
  accounts: [],
  settings: { theme: 'dark', christmas: false, default_ram_mb: 4096, java_path: '', auto_update: true },
  versions: null,
  running: {}, // instance id -> stage text
  logs: {},    // instance id -> [{line, stream}]
  target: null, // instance chosen in the Mod Library
  homeInstance: null,
  bedrock: null, // {supported, installed, version}: Bedrock Edition, Windows only
};

export async function loadAll() {
  [S.instances, S.accounts, S.settings] = await Promise.all([invoke('list_instances'), invoke('list_accounts'), invoke('get_settings')]);
  applyTheme();
  const running = await invoke('running_instances');
  running.forEach((id) => (S.running[id] = 'Running'));
}
export const applyTheme = () => {
  document.documentElement.dataset.theme = S.settings.theme || 'dark';
  document.documentElement.dataset.xmas = S.settings.christmas ? 'on' : 'off'; // the Christmas theme sits on top of dark or light
};
export const mcVersions = async () => (S.versions ??= await invoke('list_mc_versions'));
export const activeAccount = () => S.accounts.find((a) => a.active) || S.accounts[0];
export const refreshInstances = async () => (S.instances = await invoke('list_instances'));
export const refreshAccounts = async () => (S.accounts = await invoke('list_accounts'));

// Favourite instances (the heart on each instance card) come first in lists. Kept on this computer only.
const FAV_KEY = 'vesper.favourites';
const favSet = () => new Set(JSON.parse(localStorage.getItem(FAV_KEY) || '[]'));
export const isFav = (id) => favSet().has(id);
export function toggleFav(id) { const s = favSet(); s.has(id) ? s.delete(id) : s.add(id); localStorage.setItem(FAV_KEY, JSON.stringify([...s])); return s.has(id); }
export const byFav = (list) => { const s = favSet(); return [...list].sort((a, b) => s.has(b.id) - s.has(a.id)); };
