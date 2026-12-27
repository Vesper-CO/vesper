// App chrome: navigation, router, account chip, progress dock, console drawer and play helper.
import { invoke } from './api.js';
import { S, activeAccount } from './state.js';
import { $, $$, esc, md, modal, ICON, toast, errMsg, headHtml } from './util.js';
import { swapText, swapIcon, shake, revealLines, popNumber } from './fx.js';
import { CHANGELOG } from './changelog.js';

const NAV = [['home', 'Home'], ['instances', 'Instances'], ['mods', 'Mod Library'], ['hud', 'In-game HUD'], ['accounts', 'Accounts'], ['settings', 'Settings']];
const COMMUNITY = 'https://discord.gg/FpHGhHCwgU';
let views = {};
export const registerViews = (v) => (views = v);

const SIDE_KEY = 'vesper.sidebar';
const sideIcon = (collapsed) => collapsed ? ICON.expand : ICON.collapse;
function setCollapsed(on, animate = true) {
  $('#app').classList.toggle('collapsed', on);
  localStorage.setItem(SIDE_KEY, on ? '1' : '0');
  const t = $('#side-toggle');
  t.setAttribute('aria-label', on ? 'Expand the menu (Ctrl+B)' : 'Collapse the menu (Ctrl+B)'); t.title = t.getAttribute('aria-label');
  animate ? swapIcon(t, sideIcon(on)) : (t.innerHTML = sideIcon(on));
}

export function buildNav() {
  $('#nav').innerHTML = '<span class="nav-ind"></span>' + NAV.map(([id, label]) => `<button class="nav-item" data-nav="${id}" data-label="${label}">${ICON[id]}<span>${label}</span></button>`).join('');
  // not a page: a link that opens the Discord invite in the browser (main.js opens any a[data-ext]); sits above the account chip
  $('#side-extra').innerHTML = `<button class="nav-item" id="whats-new" data-label="What's new">${ICON.news}<span>What's new</span><i class="dot" hidden></i></button>`
    + `<a class="nav-item" href="${COMMUNITY}" data-ext="${COMMUNITY}" data-label="Community">${ICON.community}<span>Community</span></a>`;
  $('#whats-new').onclick = openChangelog;
  appVersion().then((v) => { if (localStorage.getItem(SEEN_KEY) !== v) $('#whats-new .dot').hidden = false; });
  $('#side-top').innerHTML = '<button class="side-toggle" id="side-toggle"></button><small>Menu</small>';
  setCollapsed(localStorage.getItem(SIDE_KEY) === '1', false);
  $('#side-toggle').onclick = () => setCollapsed(!$('#app').classList.contains('collapsed'));
  document.addEventListener('keydown', (e) => { if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'b' && !e.target.closest('input,textarea')) { e.preventDefault(); setCollapsed(!$('#app').classList.contains('collapsed')); } });
  $('#nav').addEventListener('click', (e) => { const b = e.target.closest('[data-nav]'); if (b) go(b.dataset.nav); });
  $('#acct-chip').addEventListener('click', () => go('accounts'));
  renderChip();
}

export async function go(view) {
  S.view = view;
  invoke('presence_page', { page: view }).catch(() => {});
  $$('.nav-item').forEach((b) => b.classList.toggle('active', b.dataset.nav === view));
  const act = $('.nav-item.active'), ind = $('.nav-ind');
  if (act && ind) { ind.style.height = act.offsetHeight + 'px'; ind.style.transform = `translateY(${act.offsetTop}px)`; }
  const el = $('#view');
  // let the old page blur out for a moment before the new one rises in
  const old = $('.page', el);
  if (old && !matchMedia('(prefers-reduced-motion: reduce)').matches) { old.classList.add('leaving'); await new Promise((r) => setTimeout(r, 130)); if (S.view !== view) return; }
  el.scrollTop = 0;
  try { await views[view].render(el); revealLines($$('.page-head h1, .page-head h1 + p', el), 60); } catch (e) { el.innerHTML = `<div class="page"><div class="empty">Something went wrong: ${esc(errMsg(e))}</div></div>`; }
}

// ----- changelog: what changed in each update, behind the "What's new" button -----
const SEEN_KEY = 'vesper.changelogSeen';
const appVersion = () => window.__TAURI__?.app?.getVersion?.().catch(() => '') ?? Promise.resolve('');
// '0.2.5-fix' compares as 0.2.5
const newer = (a, b) => { const x = a.split('.').map((n) => parseInt(n, 10)), y = b.split('.').map((n) => parseInt(n, 10)); for (let i = 0; i < 3; i++) if ((x[i] || 0) !== (y[i] || 0)) return (x[i] || 0) > (y[i] || 0); return false; };
const fmtDate = (d) => d ? new Date(d + 'T12:00:00').toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' }) : '';
async function openChangelog() {
  const cur = await appVersion();
  localStorage.setItem(SEEN_KEY, cur);
  $('#whats-new .dot').hidden = true;
  const entry = (c, open) => {
    const next = cur && newer(c.version, cur), here = c.version === cur;
    return `<details class="log-entry" ${open ? 'open' : ''}><summary><span class="log-ver">${esc(c.version)}</span><span class="grow"><b>${esc(c.title)}</b>
      <small class="muted">${next ? 'Coming next' : esc(fmtDate(c.date))}</small></span>${here ? '<span class="chip accent">You have this</span>' : next ? '<span class="chip">Coming next</span>' : ''}</summary>
      <ul>${c.items.map((t) => `<li>${esc(t)}</li>`).join('')}</ul></details>`;
  };
  const m = modal(`<div class="row" style="justify-content:space-between;flex-wrap:nowrap"><h2 style="margin:0">What's new in Vesper</h2><button class="icon-btn" id="cl-x" aria-label="Close">${ICON.close}</button></div>
    <p class="muted" style="margin:4px 0 14px">${cur ? `You have version ${esc(cur)}.` : ''} Click an update to see what changed.</p>
    <div class="changelog">${CHANGELOG.map((c, i) => entry(c, i < 2 && (!cur || !newer(c.version, cur) || i === 0))).join('')}</div>`);
  m.el.querySelector('#cl-x').onclick = m.close;
  revealLines(m.el.querySelectorAll('.log-entry'), 80);
}

export function renderChip() {
  const a = activeAccount();
  $('#acct-chip').innerHTML = a
    ? `${headHtml(a, 34)}<span class="meta"><b>${esc(a.name)}</b><small>Signed in</small></span>`
    : `<span class="avatar"></span><span class="meta"><b>Sign in</b><small>Microsoft account</small></span>`;
}

// ----- progress dock -----
let hideTimer;
export function showProgress({ label, done, total }) {
  const dock = $('#dock');
  let box = $('.progress', dock);
  if (!box) { dock.innerHTML = '<div class="progress edge-glow"><div class="row" style="justify-content:space-between"><b></b><small class="muted"></small></div><div class="bar"><i></i></div></div>'; box = $('.progress', dock); }
  if ($('b', box).textContent !== label) swapText($('b', box), label);
  popNumber($('small', box), `${done} / ${total}`);
  $('i', box).style.width = `${total ? (done / total) * 100 : 0}%`;
  clearTimeout(hideTimer);
  if (done >= total) hideTimer = setTimeout(() => ($('#dock').innerHTML = ''), 1400);
}

// ----- console drawer -----
let openId = null;
const lineHtml = ({ line, stream }) => {
  const lvl = (line.match(/\/(INFO|WARN|ERROR|FATAL)\]/) || [])[1] || '';
  return `<div class="${stream === 'err' ? 'err' : ''} ${lvl}">${esc(line)}</div>`;
};
export function openConsole(id) {
  openId = id;
  const inst = S.instances.find((i) => i.id === id);
  $('#console-root').innerHTML = `<div class="console"><header><b class="grow">${esc(inst?.name || 'Game log')}</b>
    <button class="btn sm danger" data-c="kill">Stop game</button><button class="btn sm" data-c="copy">Copy</button><button class="btn sm" data-c="clear">Clear</button>
    <button class="icon-btn" data-c="close" aria-label="Close">${ICON.close}</button></header><div class="log selectable">${(S.logs[id] || []).map(lineHtml).join('')}</div></div>`;
  const log = $('.log'); log.scrollTop = log.scrollHeight;
  $('.console').addEventListener('click', async (e) => {
    const c = e.target.closest('[data-c]')?.dataset.c;
    if (c === 'close') closeConsole();
    if (c === 'kill') invoke('kill_game', { id });
    if (c === 'clear') { S.logs[id] = []; $('.log').innerHTML = ''; }
    if (c === 'copy') { await navigator.clipboard.writeText((S.logs[id] || []).map((l) => l.line).join('\n')); const b = e.target.closest('[data-c]'); swapText(b, 'Copied'); setTimeout(() => swapText(b, 'Copy'), 1400); }
  });
}
export const closeConsole = () => { openId = null; $('#console-root').innerHTML = ''; };
export function appendLog(id, line, stream = 'out') {
  const list = (S.logs[id] ||= []);
  list.push({ line, stream });
  if (list.length > 5000) list.splice(0, 1000);
  if (openId === id) {
    const log = $('.log');
    if (!log) return;
    const stick = log.scrollHeight - log.scrollTop - log.clientHeight < 80;
    log.insertAdjacentHTML('beforeend', lineHtml({ line, stream }));
    if (stick) log.scrollTop = log.scrollHeight;
  }
}

// ----- play -----
export function syncPlayUI() {
  $$('[data-play]').forEach((b) => {
    const st = S.running[b.dataset.play];
    b.disabled = !!st && st !== 'Running';
    b.dataset.state = st && st !== 'Running' ? 'busy' : st ? 'running' : '';
    b.classList.toggle('edge-glow', !!st && st !== 'Running');
    if (b.classList.contains('play')) swapText(b.lastElementChild, st === 'Running' ? 'Running' : st ? 'Starting' : 'Play');
  });
  const st = S.running[S.homeInstance];
  const el = $('#stage');
  if (el) { swapText(el, st && st !== 'Running' ? st : ''); el.classList.toggle('shimmer-text', !!st && st !== 'Running'); }
}

export async function play(id) {
  if (S.instances.find((i) => i.id === id)?.loader === 'bedrock') return playBedrock(id);
  if (!S.accounts.length) { toast('Sign in with a Microsoft account first.', 'error'); $$(`[data-play="${id}"]`).forEach(shake); return setTimeout(() => go('accounts'), 520); }
  if (S.running[id]) return openConsole(id);
  S.logs[id] = [];
  S.running[id] = 'Starting';
  syncPlayUI();
  openConsole(id);
  try {
    await invoke('play', { id });
    S.running[id] = 'Running';
  } catch (e) {
    delete S.running[id];
    appendLog(id, 'Launch failed: ' + errMsg(e), 'err');
    toast(errMsg(e), 'error');
  }
  syncPlayUI();
}

// Bedrock opens on its own, with the account signed in inside the game: no log to show, and nothing to wait for.
async function playBedrock(id) {
  if (S.running[id]) return;
  S.running[id] = 'Starting';
  syncPlayUI();
  const done = () => { delete S.running[id]; syncPlayUI(); };
  try { await invoke('play', { id }); setTimeout(done, 5000); } catch (e) { done(); toast(errMsg(e), 'error'); $$(`[data-play="${id}"]`).forEach(shake); }
}

// ----- update prompt -----
export function promptUpdate(info) {
  const m = modal(`<h2>Vesper ${esc(info.version)} is available</h2>
    <p class="muted">You are on version ${esc(info.current)}.</p>
    ${info.notes ? `<div class="desc selectable" style="max-height:240px;overflow:auto;margin-top:12px">${md(info.notes)}</div>` : ''}
    <div class="foot"><button class="btn" id="later">Later</button><button class="btn primary" id="now">Update now</button></div>`);
  m.el.querySelector('#later').onclick = m.close;
  const now = m.el.querySelector('#now');
  now.onclick = async () => {
    now.disabled = true; now.textContent = 'Downloading...';
    m.el.querySelector('#later').disabled = true;
    try { await invoke('install_update'); } // the app restarts when this succeeds
    catch (e) { toast(errMsg(e), 'error'); now.disabled = false; now.textContent = 'Update now'; m.el.querySelector('#later').disabled = false; }
  };
}
