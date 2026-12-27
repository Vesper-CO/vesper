// The Mod Library for a Bedrock instance (Windows): add-ons, packs, maps and skins from CurseForge, and what is in the game.
import { invoke, pickFile } from '../api.js';
import { S } from '../state.js';
import { $, esc, md, modal, toast, errMsg, fmtNum, skeleton, ask, ICON } from '../util.js';
import { clearable, confetti, shake, swapText, popNumber, ARROW } from '../fx.js';
import { cfHtml } from './mods.js';

export const TYPES = [['addon', 'Add-ons'], ['texture', 'Texture packs'], ['vibrant', 'Vibrant Visuals'], ['map', 'Maps'], ['skin', 'Skins'], ['script', 'Scripts'], ['installed', 'Installed']];
const SORTS = [['popularity', 'Popular'], ['downloads', 'Most downloaded'], ['updated', 'Recently updated'], ['newest', 'Newest'], ['name', 'Name']];
const KIND = { behavior: 'Behavior pack', resource: 'Resource pack', skin: 'Skin pack', template: 'World template', world: 'World' };
export const B = { type: 'addon', q: '', cat: '', sort: 'popularity', hits: [], total: 0, cats: {}, token: 0 };

export const pick = (type) => { B.type = type; B.cat = ''; B.hits = []; };

/** The Mod Library's content while a Bedrock instance is chosen (mods.js draws the page around it). */
export async function show() {
  S.bedrock = await invoke('bedrock_info');
  const body = $('#body'); if (!body) return;
  if (S.bedrock.installed) return B.type === 'installed' ? installed() : browse();
  body.innerHTML = `<div class="empty" style="margin-top:16px"><b>Bedrock isn't installed on this PC</b><span>Vesper starts the Minecraft: Bedrock Edition you own. Install it from the Microsoft Store or the Xbox app, open it once, then come back.</span>
    <div class="row" style="justify-content:center"><button class="btn primary more" id="store">Open the Microsoft Store ${ARROW}</button><button class="btn" id="again">Check again</button></div></div>`;
  $('#store').onclick = () => invoke('bedrock_store').catch((e) => toast(errMsg(e), 'error'));
  $('#again').onclick = show;
}

// ---------- CurseForge ----------

async function browse() {
  const type = B.type;
  $('#body').innerHTML = `<div class="filters">
      <input type="search" id="q" placeholder="Search CurseForge" value="${esc(B.q)}" aria-label="Search">
      <select id="cat" aria-label="Category"><option value="">All categories</option></select>
      <select id="sort" aria-label="Sort">${SORTS.map(([k, v]) => `<option value="${k}" ${B.sort === k ? 'selected' : ''}>${v}</option>`).join('')}</select></div>
    <p class="muted" id="count"></p><div class="list" id="hits"></div><div class="row" style="justify-content:center;margin-top:16px"><button class="btn" id="more" hidden>Load more</button></div>`;
  let timer;
  clearable($('#q'));
  $('#q').oninput = (e) => { clearTimeout(timer); timer = setTimeout(() => { B.q = e.target.value; search(true); }, 350); };
  $('#cat').onchange = (e) => { B.cat = e.target.value; search(true); };
  $('#sort').onchange = (e) => { B.sort = e.target.value; search(true); };
  $('#more').onclick = () => search(false);
  $('#hits').onclick = (e) => {
    const card = e.target.closest('[data-p]'); if (!card) return;
    if (e.target.closest('[data-i]')) return install(card.dataset.p, e.target.closest('[data-i]'));
    openProject(card.dataset.p);
  };
  B.hits.length ? paint() : search(true);
  try {
    B.cats[type] ??= await invoke('bedrock_categories', { kind: type });
    if (B.type !== type || !$('#cat')) return;
    $('#cat').insertAdjacentHTML('beforeend', B.cats[type].map((c) => `<option value="${esc(c.id)}" ${B.cat === c.id ? 'selected' : ''}>${esc(c.name)}</option>`).join(''));
  } catch { /* filters optional */ }
}

async function search(reset) {
  const my = ++B.token; // a newer search wins
  if (reset) { B.hits = []; $('#hits').innerHTML = skeleton(6, 'mod'); }
  try {
    const r = await invoke('bedrock_search', { query: B.q, kind: B.type, category: B.cat || null, sort: B.sort, offset: B.hits.length });
    if (my !== B.token) return;
    B.hits = B.hits.concat(r.hits); B.total = r.total_hits;
    paint();
  } catch (e) { const box = $('#hits'); if (my === B.token && box) box.innerHTML = `<div class="empty">Could not reach CurseForge: ${esc(errMsg(e))}</div>`; }
}

function paint() {
  const box = $('#hits'); if (!box) return;
  popNumber($('#count'), B.total ? `${fmtNum(B.total)} results` : '');
  box.innerHTML = B.hits.length ? B.hits.map((h) => `<div class="mod" data-p="${esc(h.project_id)}" tabindex="0">
      ${h.icon_url ? `<img class="icon" loading="lazy" alt="" src="${esc(h.icon_url)}">` : '<div class="icon"></div>'}
      <div style="min-width:0"><div class="t">${esc(h.title)} <small class="muted">by ${esc(h.author)}</small></div><p>${esc(h.description)}</p>
        <div class="chips" style="margin-top:6px"><span class="chip">${fmtNum(h.downloads)} downloads</span>${(h.display_categories || []).slice(0, 3).map((c) => `<span class="chip">${esc(c)}</span>`).join('')}</div></div>
      <button class="btn primary sm" data-i="1">Install</button></div>`).join('')
    : '<div class="empty">Nothing found. Try another search or category.</div>';
  $('#more').hidden = !B.hits.length || B.hits.length >= B.total;
}

// What was put where, and how to use it.
function tell(placed) {
  const has = (k) => placed.some((p) => p.kind === k), first = placed[0]?.name || 'it';
  const names = placed.length > 1 ? `${first} and ${placed.length - 1} more` : first;
  const how = has('world') ? 'It is in your worlds.' : has('template') ? 'Create a new world from it in the game.' : has('skin') ? 'Pick it in the Dressing Room.'
    : has('behavior') ? "Turn it on in a world's settings, under Behavior Packs." : 'Turn it on in Settings, under Global Resources.';
  toast(`${placed.some((p) => p.replaced) ? 'Updated' : 'Installed'} ${names}. ${how}`, 'ok');
}

async function install(pid, btn, fileId) {
  btn.disabled = true; const old = btn.textContent;
  btn.classList.add('installing'); swapText(btn, 'Installing');
  try {
    tell(await invoke('bedrock_install', { projectId: pid, fileId: fileId ? +fileId : null }));
    btn.classList.remove('installing'); swapText(btn, 'Installed'); confetti(btn);
  } catch (e) { toast(errMsg(e), 'error'); btn.disabled = false; btn.classList.remove('installing'); swapText(btn, old); shake(btn); }
}

async function openProject(pid) {
  const m = modal('<div class="skel" style="height:220px"></div>', { wide: true });
  let p, vs;
  try { const r = await invoke('curseforge_project', { id: pid }); p = r.project; vs = r.versions; } catch (e) { m.close(); return toast(errMsg(e), 'error'); }
  const tabs = { desc: () => `<div class="desc selectable">${md(cfHtml(p.body))}</div>`,
    gallery: () => (p.gallery?.length ? `<div class="gallery">${p.gallery.map((g) => `<figure><img loading="lazy" alt="${esc(g.title || '')}" src="${esc(g.url)}"><figcaption class="muted">${esc(g.title || '')}</figcaption></figure>`).join('')}</div>` : '<p class="muted">No screenshots.</p>'),
    versions: () => vs.map((v) => `<div class="ver"><div><b>${esc(v.name)}</b> <span class="badge ${esc(v.version_type)}">${esc(v.version_type)}</span>
        <div class="muted" style="font-size:12.5px">${esc(v.version_number)}${v.game_versions.length ? `, for ${esc(v.game_versions.slice(-3).join(', '))}` : ''}</div></div>
        <button class="btn sm" data-v="${esc(v.id)}">Install</button></div>`).join('') || '<p class="muted">No versions.</p>' };
  m.el.innerHTML = `<div class="row" style="flex-wrap:nowrap;align-items:flex-start;gap:16px">
      ${p.icon_url ? `<img class="icon" style="width:72px;height:72px;border-radius:14px" alt="" src="${esc(p.icon_url)}">` : ''}
      <div class="grow"><h2 style="margin:0">${esc(p.title)}</h2><p class="muted">${esc(p.description)}</p>
        <div class="chips" style="margin-top:6px"><span class="chip">${fmtNum(p.downloads)} downloads</span><span class="chip">CurseForge</span></div></div>
      <button class="btn primary" id="inst-btn">Install</button><button class="icon-btn" id="x" aria-label="Close">${ICON.close}</button></div>
    <div class="tabs" style="margin:16px 0" id="mt">${[['desc', 'Description'], ['gallery', 'Gallery'], ['versions', 'Versions']].map(([k, v], i) => `<button class="tab ${i ? '' : 'active'}" data-k="${k}">${v}</button>`).join('')}</div>
    <div id="mb"></div>`;
  const tab = (k) => { $('#mb', m.el).innerHTML = tabs[k](); };
  tab('desc');
  $('#x', m.el).onclick = m.close;
  $('#mt', m.el).onclick = (e) => { const k = e.target.closest('[data-k]')?.dataset.k; if (!k) return; m.el.querySelectorAll('#mt .tab').forEach((t) => t.classList.toggle('active', t.dataset.k === k)); tab(k); };
  $('#inst-btn', m.el).onclick = (e) => install(pid, e.currentTarget);
  $('#mb', m.el).onclick = (e) => { const b = e.target.closest('[data-v]'); if (b) install(pid, b, b.dataset.v); };
}

// ---------- installed ----------

const day = (t) => (t ? new Date(t * 1000).toLocaleDateString(undefined, { day: 'numeric', month: 'long', year: 'numeric' }) : '');

async function installed() {
  B.token++; // a search still on its way has nowhere to go
  $('#body').innerHTML = `<div class="page-head" style="margin-top:16px"><p class="muted">Everything in your game, from Vesper or not. Turn packs on in the game: texture packs in Settings under Global Resources, add-ons in a world's settings.</p>
    <div class="actions"><button class="btn" id="add">Add a file</button><button class="btn" id="upd">Update all</button><button class="btn" id="open">Open folder</button></div></div><div class="list" id="il">${skeleton(3, 'mod')}</div>`;
  $('#open').onclick = () => invoke('bedrock_open_folder', { kind: '' }).catch((e) => toast(errMsg(e), 'error'));
  $('#add').onclick = async (e) => {
    const b = e.currentTarget, path = await pickFile([{ name: 'Bedrock packs and worlds', extensions: ['mcpack', 'mcaddon', 'mcworld', 'mctemplate', 'zip'] }]);
    if (!path) return;
    b.disabled = true; swapText(b, 'Adding');
    try { tell(await invoke('bedrock_import', { path })); } catch (err) { toast(errMsg(err), 'error'); }
    if (b.isConnected) installed();
  };
  $('#upd').onclick = async (e) => {
    const b = e.currentTarget; b.disabled = true; swapText(b, 'Checking');
    try { const n = await invoke('bedrock_update_all'); toast(n ? `Updated ${n} item${n > 1 ? 's' : ''}` : 'Everything is up to date', 'ok'); } catch (err) { toast(errMsg(err), 'error'); }
    if (b.isConnected) installed();
  };
  let items = [];
  try { items = await invoke('bedrock_installed'); } catch (e) { const box = $('#il'); if (box) box.innerHTML = `<div class="empty">${esc(errMsg(e))}</div>`; return; }
  const box = $('#il'); if (!box) return;
  box.innerHTML = items.length ? items.map((i, n) => `<div class="mod" style="grid-template-columns:44px 1fr auto auto;cursor:default">
      ${i.icon ? `<img class="icon" style="width:44px;height:44px" alt="" src="${esc(i.icon)}">` : '<div class="icon" style="width:44px;height:44px"></div>'}
      <div style="min-width:0"><div class="t">${esc(i.title)}</div><small class="muted">${KIND[i.kind]}${i.version ? ', ' + esc(i.version) : ''}${i.kind === 'world' && i.changed ? ', last played ' + esc(day(i.changed)) : ''}${i.project && i.project !== i.title ? ', from ' + esc(i.project) : ''}</small></div>
      ${i.kind === 'world' ? `<button class="btn sm" data-n="${n}" data-a="bak">Back up</button>` : '<span></span>'}
      <button class="btn sm danger" data-n="${n}" data-a="rm">Remove</button></div>`).join('')
    : '<div class="empty">Nothing here yet. Browse the tabs above, or add a .mcpack, .mcaddon or .mcworld file you have.</div>';
  box.onclick = async (e) => {
    const b = e.target.closest('[data-a]'); if (!b) return; const i = items[+b.dataset.n];
    try {
      if (b.dataset.a === 'bak') {
        b.disabled = true; swapText(b, 'Backing up');
        const file = await invoke('bedrock_backup', { folder: i.folder });
        toast(`Saved ${file}`, 'ok'); b.disabled = false; swapText(b, 'Back up');
        invoke('bedrock_open_folder', { kind: 'backups' }).catch(() => {});
      }
      if (b.dataset.a === 'rm' && await ask(`Remove "${i.title}" from Minecraft? It goes to the Recycle Bin, so you can still get it back.`, 'Remove')) {
        await invoke('bedrock_remove', { kind: i.kind, folder: i.folder });
        toast(`Removed ${i.title}`, 'ok'); installed();
      }
    } catch (err) { toast(errMsg(err), 'error'); b.disabled = false; if (b.dataset.a === 'bak') swapText(b, 'Back up'); }
  };
}
