import { invoke, listen } from '../api.js';
import { S, applyTheme } from '../state.js';
import { $, esc, toast, errMsg, ramLabel, modal, ask } from '../util.js';
import { promptUpdate } from '../shell.js';
import { popNumber } from '../fx.js';

const ico = (d) => `<svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round">${d}</svg>`;
const MOON = ico('<path d="M21 13A9 9 0 1111 3a7 7 0 0010 10z"/>');
const SUN = ico('<circle cx="12" cy="12" r="4.2"/><path d="M12 2.5v2.4M12 19.1v2.4M2.5 12h2.4M19.1 12h2.4M5.3 5.3l1.7 1.7M17 17l1.7 1.7M5.3 18.7L7 17M17 7l1.7-1.7"/>');

export async function render(el) {
  const s = S.settings;
  el.innerHTML = `<div class="page" style="max-width:720px">
    <div class="page-head"><div><h1>Settings</h1></div></div>
    <div class="card"><h3>Appearance</h3>
      <div class="row"><button class="btn ${s.theme === 'dark' ? 'primary' : ''}" data-theme="dark" style="display:inline-flex;align-items:center;gap:8px">${MOON}Dark</button><button class="btn ${s.theme === 'light' ? 'primary' : ''}" data-theme="light" style="display:inline-flex;align-items:center;gap:8px">${SUN}Light</button></div>
      <p class="muted" style="margin:0">Dark is a starry night with a moon. Light is a sunny day.</p>
      <div class="row" style="justify-content:space-between"><span>Christmas theme<br><small class="muted">Snow, Christmas trees, red and green. Works with dark and light.</small></span><button class="switch ${s.christmas ? 'on' : ''}" id="xmas" role="switch" aria-checked="${!!s.christmas}"></button></div></div>
    <h2>Game</h2>
    <div class="card">
      <label class="field"><span>Default memory for new instances: <b id="ramv">${ramLabel(s.default_ram_mb)}</b></span><input type="range" id="ram" min="1024" max="16384" step="512" value="${s.default_ram_mb}"></label>
      <label class="field"><span>Custom Java (optional)</span><input type="text" id="java" value="${esc(s.java_path)}" placeholder="Leave empty to use the Java that Mojang provides"></label>
    </div>
    <h2>Phone</h2>
    <div class="card"><div class="row" style="justify-content:space-between;align-items:center;gap:14px"><span>Play Java Edition on your phone<br><small class="muted">Sends this computer's Rust resources to Vesper for iOS and Android over your Wi-Fi. They are made from your own Minecraft, so nothing leaves your network.</small></span><button class="btn primary" id="phone">Send to phone</button></div></div>
    <h2>Discord</h2>
    <div class="card" id="dc"></div>
    <h2>Storage</h2>
    <div class="card" id="store"><p class="muted" style="margin:0">Adding up sizes…</p></div>
    <h2>Updates</h2>
    <div class="card"><div class="row" style="justify-content:space-between"><span>Check for updates when Vesper starts</span><button class="switch ${s.auto_update ? 'on' : ''}" id="auto" role="switch" aria-checked="${s.auto_update}" aria-label="Check for updates on start"></button></div>
      <div class="row"><button class="btn" id="check">Check for updates</button><button class="btn" id="data">Open data folder</button></div></div>
    <p class="muted" style="margin-top:22px">Vesper is an unofficial launcher. It is not approved by or associated with Mojang or Microsoft. Minecraft game files are downloaded from Mojang's servers on your computer and are never redistributed by Vesper.</p>
  </div>`;
  const save = async () => { try { await invoke('save_settings', { settings: S.settings }); } catch (e) { toast(errMsg(e), 'error'); } };
  el.querySelectorAll('[data-theme]').forEach((b) => b.onclick = async () => { S.settings.theme = b.dataset.theme; applyTheme(); await save(); render(el); });
  $('#xmas').onclick = async () => { S.settings.christmas = !S.settings.christmas; applyTheme(); await save(); render(el); };
  $('#ram').oninput = (e) => { S.settings.default_ram_mb = +e.target.value; popNumber($('#ramv'), ramLabel(+e.target.value)); };
  $('#ram').onchange = save;
  $('#java').onchange = (e) => { S.settings.java_path = e.target.value; save(); };
  $('#auto').onclick = (e) => { S.settings.auto_update = !S.settings.auto_update; e.target.classList.toggle('on', S.settings.auto_update); e.target.setAttribute('aria-checked', S.settings.auto_update); save(); };
  const dc = $('#dc');
  let avail = false;
  try { avail = await invoke('presence_available'); } catch { /* an older build */ }
  dc.innerHTML = avail
    ? `<div class="row" style="justify-content:space-between"><span>Show what I am playing on Discord</span><button class="switch ${s.discord_presence ? 'on' : ''}" id="dcs" role="switch" aria-checked="${!!s.discord_presence}" aria-label="Discord Rich Presence"></button></div>
       <p class="muted" style="margin:8px 0 0">Shows the instance name and Minecraft version, and in Vesper's Rust client whether you are in singleplayer or multiplayer. Never server addresses or accounts.</p>`
    : '<p class="muted" style="margin:0">Discord Rich Presence is not set up in this build of Vesper: it was made without a Discord application ID. Add the DISCORD_APP_ID variable to the repository and release again.</p>';
  const dcs = $('#dcs');
  if (dcs) dcs.onclick = (e) => { S.settings.discord_presence = !S.settings.discord_presence; e.target.classList.toggle('on', S.settings.discord_presence); e.target.setAttribute('aria-checked', S.settings.discord_presence); save(); };
  $('#data').onclick = () => invoke('open_data_folder');
  drawStorage();
  $('#phone').onclick = sendToPhone;
  $('#check').onclick = async () => {
    try { const info = await invoke('check_update'); if (!info) return toast('Vesper is up to date', 'ok'); promptUpdate(info); } catch (e) { toast(errMsg(e), 'error'); }
  };
}

const mb = (n) => `${(n / 1048576).toFixed(0)} MB`;
const bytes = (n) => (n >= 1 << 30 ? `${(n / (1 << 30)).toFixed(1)} GB` : `${Math.max(1, Math.round(n / 1048576))} MB`);

// Downloaded game versions and the Rust edition's builds: unused ones can go (instances are deleted in Instances).
async function drawStorage() {
  const el = $('#store');
  if (!el) return;
  let s;
  try { s = await invoke('storage_list'); } catch (e) { el.innerHTML = `<p class="muted" style="margin:0">${esc(errMsg(e))}</p>`; return; }
  const row = (title, sub, button) => `<div class="row" style="justify-content:space-between;align-items:center;gap:14px"><span>${title}<br><small class="muted">${sub}</small></span>${button}</div>`;
  const versions = s.versions.map((v) => row(esc(v.id), `${bytes(v.size)}${v.used_by.length ? ` · used by ${esc(v.used_by.join(', '))}` : ' · not used by any instance'}`,
    v.used_by.length ? '' : `<button class="btn" data-del-ver="${esc(v.id)}">Delete</button>`)).join('');
  const builds = s.rust_builds.map((b) => row(`Rust edition ${esc(b.id)}`, `${bytes(b.size)} · ${b.current ? 'the one Play uses' : 'an earlier build'}`,
    b.current ? '' : `<button class="btn" data-del-rust="${esc(b.id)}">Delete</button>`)).join('');
  el.innerHTML = `<h3>Game versions</h3>
    <p class="muted" style="margin:0">Versions Vesper downloaded for your instances. One no instance uses can be deleted; Play downloads it again if it's needed. To delete an instance, open it in Instances.</p>
    ${versions || '<p class="muted" style="margin:0">None downloaded yet.</p>'}
    ${builds ? `<h3>Rust edition</h3>${builds}` : ''}`;
  el.onclick = async (e) => {
    const b = e.target.closest('[data-del-ver],[data-del-rust]');
    if (!b) return;
    const ver = b.dataset.delVer;
    const id = ver || b.dataset.delRust;
    if (!await ask(ver ? `Delete Minecraft ${id}? Play downloads it again if an instance needs it.` : `Delete the Rust edition's build ${id} and its prepared files?`, 'Delete')) return;
    try {
      await invoke(ver ? 'delete_version' : 'delete_rust_build', { id });
      toast(ver ? `Deleted ${id}` : 'Build deleted', 'ok');
    } catch (err) { toast(errMsg(err), 'error'); }
    drawStorage();
  };
}

// The pairing code and the transfer. Closing the window stops sharing.
async function sendToPhone() {
  let info;
  try { info = await invoke('phone_share_start'); } catch (e) { return toast(errMsg(e), 'error'); }
  let un = null;
  const m = modal(`<h2>Send to phone</h2>
    <p class="muted">On your phone, open Vesper, switch to <b>Java</b> and tap <b>Get from computer</b>. Pick <b>${esc(info.name)}</b> and enter this code:</p>
    <div style="font:700 40px/1.1 ui-monospace,Consolas,monospace;letter-spacing:.18em;text-align:center;padding:12px 0">${esc(info.code)}</div>
    ${info.address ? `<p class="muted" style="text-align:center;margin-top:0">Not listed on the phone? Type <b>${esc(info.address)}</b> there instead.</p>` : ''}
    <p id="ps-state">Waiting for your phone… (${info.files.toLocaleString()} files, ${mb(info.bytes)})</p>
    <div class="bar" id="ps-bar" hidden><i style="width:0%"></i></div>
    <p class="muted" style="font-size:12.5px">The phone and this computer must be on the same Wi-Fi. If Windows asks whether Vesper may use the network, allow it, and tick <b>Public networks</b> too if your Wi-Fi is set to Public, or the phone won't find this computer.</p>
    <div class="foot"><button class="btn" id="ps-stop">Stop sharing</button></div>`, { onClose: () => { invoke('phone_share_stop').catch(() => {}); if (un) un(); } });
  const state = $('#ps-state', m.el);
  const bar = $('#ps-bar', m.el);
  $('#ps-stop', m.el).onclick = m.close;
  un = await listen('phone-share', (p) => {
    if (!state.isConnected) return;
    if (p.state === 'connected') state.textContent = 'Phone connected. Starting…';
    else if (p.state === 'sending' || p.state === 'sent') {
      bar.hidden = false;
      bar.firstElementChild.style.width = `${Math.round((p.sent / p.total) * 100)}%`;
      state.textContent = p.state === 'sent' ? 'Sent. Your phone is checking the files.' : `Sending… ${mb(p.sent)} of ${mb(p.total)}`;
    } else if (p.state === 'done') { toast('Your phone has the files. Java Edition is ready there.', 'ok'); m.close(); }
    else if (p.state === 'wrong-code') state.textContent = `The phone entered a wrong code (${p.tries_left} tries left).`;
    else if (p.state === 'closed') state.textContent = p.reason;
    else if (p.state === 'error') state.textContent = `The transfer stopped: ${p.message}`;
  });
}
