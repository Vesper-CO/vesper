// Vesper mobile UI. In the iOS app, bridge.js provides invoke/listen (native code + ported
// CurseForge/Modrinth logic); in a plain browser it runs on small mock data so the layout can be checked.
// Java mode is a placeholder until Java Edition runs here through Horizon (Minecraft rewritten in Rust).
'use strict';

const T = window.__TAURI__;
const $ = (s, el = document) => el.querySelector(s);
const $$ = (s, el = document) => [...el.querySelectorAll(s)];
const esc = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const num = (n) => (n >= 1e6 ? (n / 1e6).toFixed(1).replace(/\.0$/, '') + 'M' : n >= 1e3 ? (n / 1e3).toFixed(1).replace(/\.0$/, '') + 'K' : String(n || 0));
const size = (b) => (b >= 1 << 20 ? (b / (1 << 20)).toFixed(1) + ' MB' : Math.max(1, Math.round(b / 1024)) + ' KB');
const ago = (iso) => {
  const d = (Date.now() - new Date(iso).getTime()) / 864e5;
  return d < 1 ? 'today' : d < 2 ? 'yesterday' : d < 30 ? Math.floor(d) + ' days ago' : d < 365 ? Math.floor(d / 30) + ' mo ago' : Math.floor(d / 365) + ' yr ago';
};

const invoke = T ? T.core.invoke : mockInvoke;
const listen = T ? T.event.listen : async () => () => {};

const ICON = {
  pack: '<svg viewBox="0 0 24 24"><path d="M12 3 3 7.5 12 12l9-4.5zM3 7.5v9L12 21l9-4.5v-9M12 12v9"/></svg>',
  get: '<svg viewBox="0 0 24 24"><path d="M12 4v11m0 0-4.5-4.5M12 15l4.5-4.5M5 19h14"/></svg>',
  share: '<svg viewBox="0 0 24 24"><path d="M12 3v12M12 3 8 7M12 3l4 4M6 11H5a1 1 0 0 0-1 1v8a1 1 0 0 0 1 1h14a1 1 0 0 0 1-1v-8a1 1 0 0 0-1-1h-1"/></svg>',
  more: '<svg viewBox="0 0 24 24"><circle cx="5" cy="12" r="1.3"/><circle cx="12" cy="12" r="1.3"/><circle cx="19" cy="12" r="1.3"/></svg>',
  ext: '<svg viewBox="0 0 24 24"><path d="M14 4h6v6M20 4l-9 9M18 14v5a1 1 0 0 1-1 1H5a1 1 0 0 1-1-1V7a1 1 0 0 1 1-1h5"/></svg>',
  empty: '<svg viewBox="0 0 24 24"><path d="M12 3 3 7.5 12 12l9-4.5zM3 7.5v9L12 21l9-4.5v-9"/></svg>',
  play: '<svg viewBox="0 0 24 24"><path d="M8 5v14l11-7z" fill="currentColor"/></svg>',
  link: '<svg viewBox="0 0 24 24"><path d="M10 14a4.5 4.5 0 0 0 6.4 0l3-3a4.5 4.5 0 0 0-6.4-6.4l-1.2 1.2M14 10a4.5 4.5 0 0 0-6.4 0l-3 3a4.5 4.5 0 0 0 6.4 6.4l1.2-1.2"/></svg>',
  file: '<svg viewBox="0 0 24 24"><path d="M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8zM14 3v5h5"/></svg>',
};

const CLASSES = [
  { key: 'all', id: 0, name: 'All' },
  { key: 'addons', id: 4984, name: 'Add-ons' },
  { key: 'textures', id: 6929, name: 'Texture packs' },
  { key: 'vibrant', id: 6929, name: 'Vibrant Visuals', query: 'vibrant visuals' },
  { key: 'maps', id: 6913, name: 'Maps' },
  { key: 'skins', id: 6925, name: 'Skins' },
  { key: 'scripts', id: 6940, name: 'Scripts' },
];

const SORTS = {
  bedrock: [['popularity', 'Popular'], ['downloads', 'Most downloaded'], ['updated', 'Recently updated'], ['featured', 'Featured'], ['name', 'Name']],
};
const store = {
  get: (k, d) => { try { return localStorage.getItem('vesper.' + k) ?? d; } catch { return d; } },
  set: (k, v) => { try { localStorage.setItem('vesper.' + k, v); } catch {} },
};

const state = {
  ed: store.get('ed', 'bedrock') === 'java' ? 'java' : 'bedrock',
  cls: CLASSES[0], query: '', sort: 'popularity', index: 0, total: 0, hits: [], lib: [], downloaded: new Map(), seq: 0,
};
const isJava = () => state.ed === 'java';

// ---------- toast / sheet ----------
let toastTimer, toastGone;
// kind: 'ok' (a check that comes out of a blur), 'busy' (shimmering text), or nothing.
function toast(msg, err = false, kind = '') {
  const t = $('#toast');
  clearTimeout(toastTimer);
  clearTimeout(toastGone);
  t.innerHTML = (kind === 'ok' ? FX.okCheck : '') + `<span${kind === 'busy' ? ' class="fx-shimmer"' : ''}>${esc(msg)}</span>`;
  t.className = 'toast' + (err ? ' err' : '');
  t.hidden = false;
  t.style.animation = 'none';
  void t.offsetWidth; // restart the arrival
  t.style.animation = '';
  if (err) FX.shake(t, 260);
  // It arrives on a spring and leaves quicker (fx.css .out).
  toastTimer = setTimeout(() => {
    t.classList.add('out');
    toastGone = setTimeout(() => (t.hidden = true), FX.still() ? 0 : 170);
  }, err ? 5200 : 3000);
}
const fail = (e) => toast(String(e?.message || e), true);

function openSheet(html) {
  $('#sheet-body').onclick = null;
  $('#sheet-body').innerHTML = html;
  $('#scrim').hidden = false;
  $('#sheet').hidden = false;
  $('#sheet').scrollTop = 0;
}
let sharing = null; // the Get from computer sheet, while it's open
function closeSheet() {
  $('#scrim').hidden = true;
  $('#sheet').hidden = true;
  if (sharing) { sharing.close(); sharing = null; }
}
$('#scrim').addEventListener('click', closeSheet);
// swipe the sheet down to close
(() => {
  const sh = $('#sheet');
  let y0 = null;
  sh.addEventListener('touchstart', (e) => { y0 = sh.scrollTop <= 0 ? e.touches[0].clientY : null; }, { passive: true });
  sh.addEventListener('touchmove', (e) => {
    if (y0 == null) return;
    const dy = e.touches[0].clientY - y0;
    if (dy > 0) sh.style.transform = `translateY(${dy}px)`;
  }, { passive: true });
  sh.addEventListener('touchend', (e) => {
    if (y0 == null) return;
    const dy = e.changedTouches[0].clientY - y0;
    sh.style.transform = '';
    if (dy > 110) closeSheet();
    y0 = null;
  });
})();

// ---------- tabs ----------
let nativeBar = false;
function show(tab, fromNative = false) {
  if (nativeBar && !fromNative) invoke('set_tab', { id: tab }).catch(() => {});
  $$('#tabs button').forEach((b) => b.classList.toggle('active', b.dataset.tab === tab));
  $$('.page').forEach((p) => (p.hidden = p.dataset.page !== tab));
  $('#view').scrollTop = 0;
  if (tab === 'library') loadLibrary();
}
$$('#tabs button').forEach((b) => b.addEventListener('click', () => show(b.dataset.tab)));
// On iOS the tab bar is a native UITabBar (Liquid Glass on iOS 26); it calls back into the page here.
window.vesperNativeTab = (id) => show(id, true);
async function setupNativeBar() {
  try {
    const r = await invoke('native_bar', {
      items: [
        { id: 'discover', title: 'Discover', symbol: 'safari' },
        { id: 'library', title: 'Library', symbol: 'square.stack.3d.up' },
        { id: 'guide', title: 'Guide', symbol: 'info.circle' },
      ],
      selected: $('#tabs button.active')?.dataset.tab || 'discover',
    });
    if (r && r.native) {
      nativeBar = true;
      document.documentElement.classList.add('native-bar');
      document.documentElement.style.setProperty('--bar', (r.height || 49) + 'px');
      refreshBadge();
    }
  } catch {}
}

// ---------- discover ----------
function renderClasses() {
  $('#classes').innerHTML = CLASSES.map((c) => `<button class="chip ${c.key === state.cls.key ? 'on' : ''}" data-k="${c.key}">${esc(c.name)}</button>`).join('');
}
function renderSort() {
  const opts = SORTS.bedrock;
  if (!opts.some(([v]) => v === state.sort)) state.sort = opts[0][0];
  $('#sort span').textContent = opts.find(([v]) => v === state.sort)[1];
}
$('#classes').addEventListener('click', (e) => {
  const b = e.target.closest('.chip');
  if (!b) return;
  state.cls = CLASSES.find((c) => c.key === b.dataset.k);
  FX.haptic('select');
  renderClasses();
  search(true);
});

let qTimer;
$('#q').addEventListener('input', (e) => {
  $('#q-clear').hidden = !e.target.value;
  clearTimeout(qTimer);
  qTimer = setTimeout(() => { state.query = e.target.value; search(true); }, 380);
});
$('#q').addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.target.blur(); } });
$('#sort').addEventListener('click', async (e) => {
  const v = await FX.menu(e.currentTarget, SORTS.bedrock, state.sort);
  if (v && v !== state.sort) { state.sort = v; renderSort(); search(true); }
});
$('#q-clear').addEventListener('click', async () => {
  clearTimeout(qTimer);
  $('#q-clear').hidden = true;
  await FX.dissolveClear($('#q'));
  if (state.query) { state.query = ''; search(true); }
});
$('#more').addEventListener('click', () => search(false));

async function search(reset) {
  const seq = ++state.seq;
  if (isJava()) return;
  if (reset) {
    state.index = 0;
    state.hits = [];
    $('#results').innerHTML = '<div class="skel"></div>'.repeat(5);
    $('#more').hidden = true;
  }
  $('#more').disabled = true;
  const q = [state.cls.query, state.query].filter(Boolean).join(' ');
  try {
    const r = await invoke('cf_search', { classId: state.cls.id, query: q, sort: state.sort, index: state.index });
    if (seq !== state.seq) return;
    const from = state.hits.length;
    state.hits.push(...r.hits);
    state.total = r.total || 0;
    state.index += r.hits.length;
    renderResults(from);
  } catch (e) {
    if (seq !== state.seq) return;
    $('#results').innerHTML = `<div class="empty">${ICON.empty}<b>Couldn't reach CurseForge</b><span class="small">${esc(e)}</span><button class="btn sm" id="retry">Try again</button></div>`;
    $('#retry').onclick = () => search(true);
  } finally {
    $('#more').disabled = false;
  }
}

function kindTag(p) {
  const c = CLASSES.find((x) => x.id === p.classId && !x.query);
  const vib = (p.name + ' ' + (p.categories || []).join(' ') + ' ' + p.summary).toLowerCase();
  const tags = [];
  if (c && c.id) tags.push(`<span class="tag">${esc(c.name.replace(/s$/, ''))}</span>`);
  if (/vibrant|pbr|deferred/.test(vib)) tags.push('<span class="tag accent">Vibrant Visuals</span>');
  if (/newb|material\.bin|renderdragon shader/.test(vib)) tags.push('<span class="tag warn">Shader: jailbreak</span>');
  return tags.join('');
}

function resultHTML(p, i) {
  const dl = state.downloaded.get(p.id);
  const can = p.latest && p.latest.url && p.allowed;
  const btn = dl
    ? `<button class="btn primary sm grow" data-act="mc" data-i="${i}">${ICON.share}Open in Minecraft</button>`
    : can
    ? `<button class="btn primary sm grow" data-act="get" data-i="${i}">${ICON.get}Get${p.latest.size ? ' · ' + size(p.latest.size) : ''}</button>`
    : `<button class="btn sm grow" data-act="web" data-i="${i}">Get on CurseForge${FX.icons.arrow}</button>`;
  return `<article class="item" data-i="${i}">
    ${p.icon ? `<img class="ic" src="${esc(p.icon)}" alt="" loading="lazy">` : `<div class="ic">${ICON.pack}</div>`}
    <div class="meta">
      <div class="name">${esc(p.name)}</div>
      <div class="sub">${esc(p.author || '')} · ${num(p.downloads)} downloads${p.updated ? ' · ' + ago(p.updated) : ''}</div>
      <div class="desc">${esc(p.summary)}</div>
      <div class="tags">${kindTag(p)}</div>
    </div>
    <div class="actions">${btn}<button class="btn sm" data-act="info" data-i="${i}" aria-label="Details">${ICON.more}</button></div>
    <div class="bar"></div>
  </article>`;
}

function renderResults(from = 0) {
  const list = $('#results');
  FX.digits($('#count'), state.total ? `${num(state.total)} results` : '');
  if (!state.hits.length) {
    list.innerHTML = `<div class="empty">${ICON.empty}<b>Nothing found</b><span class="small">Try another word or category.</span></div>`;
    FX.reveal(list);
  } else {
    list.innerHTML = state.hits.map(resultHTML).join('');
    FX.reveal(list, from);
  }
  $('#more').hidden = state.index >= Math.min(state.total, 10000) || !state.hits.length;
}

$('#results').addEventListener('click', async (e) => {
  const b = e.target.closest('[data-act]');
  const card = e.target.closest('.item');
  if (!card) return;
  const p = state.hits[+card.dataset.i];
  if (!b) return projectSheet(p);
  const act = b.dataset.act;
  if (act === 'info') return projectSheet(p);
  if (act === 'web') return openUrl(p.url);
  if (act === 'mc') return shareFile(state.downloaded.get(p.id), b);
  if (act === 'get') {
    const info = await getFile(p.latest, card, b);
    if (info) {
      state.downloaded.set(p.id, info.file);
      card.outerHTML = resultHTML(p, +card.dataset.i);
    }
  }
});

async function getFile(file, card, btn) {
  const id = 'dl' + Math.random().toString(36).slice(2);
  const bar = card && $('.bar', card);
  const label = btn && btn.innerHTML;
  if (btn) { btn.disabled = true; FX.swap(btn, '<span class="fx-shimmer">Downloading…</span>'); }
  const un = await listen('progress', (ev) => {
    if (ev.payload.id !== id) return;
    const { got, total } = ev.payload;
    if (bar && total) bar.style.width = Math.round((got / total) * 100) + '%';
    const s = btn && btn.querySelector('.fx-shimmer');
    if (s) s.textContent = total ? `${Math.round((got / total) * 100)}%` : size(got);
  });
  try {
    const info = await invoke('download', { url: file.url, id, fileName: file.fileName });
    toast(`Saved ${info.title}. Tap Open in Minecraft to import it.`, false, 'ok');
    refreshCount();
    if (info.warnings.some((w) => w.includes('material.bin'))) toast('Heads up: this pack has material.bin shaders, and stock iOS Minecraft ignores them.', true);
    if (btn && btn.isConnected) {
      await FX.swap(btn, `${FX.icons.check}Saved`);
      FX.confetti(btn);
      await FX.wait(FX.still() ? 0 : 650);
    }
    return info;
  } catch (e) {
    fail(e);
    if (btn) { btn.disabled = false; FX.swap(btn, label); }
    return null;
  } finally {
    un();
    if (bar) bar.style.width = '0';
  }
}

async function projectSheet(p) {
  openSheet(`<div class="head">${p.icon ? `<img src="${esc(p.icon)}" alt="">` : `<div class="ic"></div>`}<div><h2>${esc(p.name)}</h2><div class="muted small">${esc(p.author || '')} · ${num(p.downloads)} downloads</div></div></div>
    <p class="muted">${esc(p.summary)}</p><div class="spinner"></div>`);
  let d;
  try {
    d = await invoke('cf_project', { id: p.id });
  } catch (e) {
    $('.spinner', $('#sheet')).outerHTML = `<div class="warnbox">${esc(e)}</div>`;
    return;
  }
  if ($('#sheet').hidden) return;
  const files = (d.files || []).slice(0, 12);
  const blocked = !d.allowed;
  $('.spinner', $('#sheet')).outerHTML = `<div class="fx-reveal" style="display:grid;gap:12px">
    ${d.screenshots?.length ? `<div class="shots">${d.screenshots.map((s) => `<img src="${esc(s)}" alt="" loading="lazy">`).join('')}</div>` : ''}
    <div class="tags row wrap">${kindTag(d)}${(d.categories || []).slice(0, 4).map((c) => `<span class="tag">${esc(c)}</span>`).join('')}</div>
    ${blocked ? `<div class="warnbox">The author doesn't let other apps download this. Get it on CurseForge, then import the file here.</div>` : ''}
    <b>Files</b>
    <div class="files">${files.map((f, i) => `<div class="file"><div class="fn"><b>${esc(f.fileName)}</b><small>${esc((f.versions || []).slice(0, 3).join(', ') || '')}${f.size ? ' · ' + size(f.size) : ''} · ${ago(f.date)}</small></div>
      ${f.url && !blocked ? `<button class="btn primary sm" data-f="${i}">${ICON.get}Get</button>` : ''}</div>`).join('') || '<span class="muted">No files.</span>'}</div>
    <button class="btn wide" data-web>Open on CurseForge${FX.icons.arrow}</button></div>`;
  $('#sheet-body').onclick = async (e) => {
    if (e.target.closest('[data-web]')) return openUrl(d.url);
    const b = e.target.closest('[data-f]');
    if (!b) return;
    const info = await getFile(files[+b.dataset.f], null, b);
    if (info) {
      state.downloaded.set(p.id, info.file);
      b.outerHTML = `<button class="btn primary sm" data-mc="${esc(info.file)}">${ICON.share}Open in Minecraft</button>`;
      const idx = state.hits.indexOf(p);
      const card = $(`#results .item[data-i="${idx}"]`);
      if (card) card.outerHTML = resultHTML(p, idx);
    }
  };
  $('#sheet-body').addEventListener('click', (e) => {
    const m = e.target.closest('[data-mc]');
    if (m) shareFile(m.dataset.mc, m);
  });
}

// ---------- library ----------
function libTags(x) {
  const t = [`<span class="tag">${esc(x.kind)}</span>`];
  if (x.version) t.push(`<span class="tag">v${esc(x.version)}</span>`);
  if (x.vibrant) t.push('<span class="tag accent">Vibrant Visuals</span>');
  if (x.scripts) t.push('<span class="tag">Scripts</span>');
  if (x.shader_bin) t.push('<span class="tag warn">Shader: jailbreak only</span>');
  if (x.ext === 'unknown') t.push('<span class="tag bad">Not a pack</span>');
  if (x.min_engine) t.push(`<span class="tag">MC ${esc(x.min_engine)}+</span>`);
  return t.join('');
}

function libHTML(x, i) {
  return `<article class="item" data-i="${i}">
    ${x.icon ? `<img class="ic" src="${esc(x.icon)}" alt="">` : `<div class="ic">${ICON.pack}</div>`}
    <div class="meta">
      <div class="name">${esc(x.title)}</div>
      <div class="sub">${esc(x.file)} · ${size(x.size)}</div>
      ${x.description ? `<div class="desc">${esc(x.description)}</div>` : ''}
      <div class="tags">${libTags(x)}</div>
    </div>
    <div class="actions">
      <button class="btn primary sm grow" data-act="mc" ${x.ext === 'unknown' ? 'disabled' : ''}>${ICON.share}Open in Minecraft</button>
      <button class="btn sm" data-act="info" aria-label="More">${ICON.more}</button>
    </div>
  </article>`;
}

async function loadLibrary() {
  if (isJava()) return hzLoadInstalled();
  try {
    state.lib = await invoke('library');
  } catch (e) {
    return fail(e);
  }
  refreshBadge();
  const el = $('#library');
  el.innerHTML = state.lib.length
    ? state.lib.map(libHTML).join('')
    : `<div class="empty">${ICON.empty}<b>No packs yet</b><span class="small">Get one in Discover, or import a file or link with +.</span><button class="btn primary sm" id="go-disc">Browse packs</button></div>`;
  FX.reveal(el);
  const go = $('#go-disc');
  if (go) go.onclick = () => show('discover');
}

function refreshBadge() {
  const n = isJava() ? 0 : state.lib.length;
  const b = $('#lib-count');
  b.hidden = !n;
  FX.digits(b, n ? String(n) : '');
  if (nativeBar) invoke('set_badge', { id: 'library', value: n ? String(n) : null }).catch(() => {});
}
async function refreshCount() {
  try { state.lib = await invoke('library'); refreshBadge(); } catch {}
}

$('#library').addEventListener('click', (e) => {
  const card = e.target.closest('.item');
  if (!card) return;
  const x = state.lib[+card.dataset.i];
  const b = e.target.closest('[data-act]');
  if (b && b.dataset.act === 'mc') return shareFile(x.file, b);
  packSheet(x);
});

function packSheet(x) {
  openSheet(`<div class="head">${x.icon ? `<img src="${esc(x.icon)}" alt="">` : `<div class="ic"></div>`}<div><h2>${esc(x.title)}</h2><div class="muted small">${esc(x.kind)} · ${size(x.size)}</div></div></div>
    ${x.description ? `<p class="muted">${esc(x.description)}</p>` : ''}
    <div class="tags row wrap">${libTags(x)}</div>
    ${x.warnings.map((w) => `<div class="warnbox ${w.startsWith('Vibrant') ? 'info' : ''}">${esc(w)}</div>`).join('')}
    ${x.packs.length > 1 ? `<b>Inside</b><div class="packlist fx-stack">${x.packs.map((p, i) => `<div style="--i:${i}"><b>${esc(p.name)}</b><span>${esc(p.kind)}${p.version ? ' · v' + esc(p.version) : ''}</span></div>`).join('')}</div>` : ''}
    <div class="muted small">File: ${esc(x.file)}</div>
    <div class="actions">
      <button class="btn primary" data-a="share" ${x.ext === 'unknown' ? 'disabled' : ''}>${ICON.share}Open in Minecraft</button>
      <button class="btn" data-a="openin" ${x.ext === 'unknown' ? 'disabled' : ''}>Open in… (Minecraft only)</button>
      <button class="btn" data-a="reveal">Show in Files</button>
      <button class="btn danger" data-a="del">Delete from Vesper</button>
    </div>`);
  $('#sheet-body').onclick = async (e) => {
    const a = e.target.closest('[data-a]')?.dataset.a;
    if (!a) return;
    if (a === 'share') return shareFile(x.file, e.target.closest('[data-a]'));
    if (a === 'openin') {
      try {
        const r = await invoke('open_in', { file: x.file });
        if (r && r.shown === false) toast("No app took this file. Use Open in Minecraft instead.", true);
      } catch (err) { fail(err); }
      return;
    }
    if (a === 'reveal') return invoke('reveal', { file: x.file }).catch(fail);
    if (a === 'del') {
      const b = e.target.closest('[data-a]');
      if (b.dataset.sure !== '1') { b.dataset.sure = '1'; FX.haptic('rigid'); FX.swap(b, 'Tap again to delete'); return; }
      try {
        await invoke('delete_pack', { file: x.file });
        for (const [k, v] of state.downloaded) if (v === x.file) state.downloaded.delete(k);
        closeSheet();
        toast('Deleted. Anything you already imported stays in Minecraft.');
        loadLibrary();
      } catch (err) { fail(err); }
    }
  };
}

async function shareFile(file, btn) {
  if (!file) return;
  try {
    const r = await invoke('share_pack', { file });
    if (r && r.completed && /minecraft|copy/i.test(r.activity || '')) {
      toast('Sent to Minecraft.', false, 'ok');
      FX.haptic('success');
      FX.burst(btn);
    }
  } catch (e) {
    fail(e);
  }
}

async function openUrl(url) {
  if (!url) return;
  try { await invoke('open_url', { url }); } catch (e) { fail(e); }
}
$$('[data-link]').forEach((b) => b.addEventListener('click', () => openUrl(b.dataset.link)));
$('#files-btn').addEventListener('click', () => invoke('reveal', { file: null }).catch(fail));

// ---------- import ----------
function importSheet(focusLink = false) {
  openSheet(`<h2>Import</h2>
    <p class="muted small">Paste a direct link to a .mcpack, .mcaddon, .mcworld or .zip, or pick a file you downloaded in Safari.</p>
    <input type="url" id="imp-url" placeholder="https://…/pack.mcpack" autocapitalize="off" autocorrect="off" inputmode="url">
    <div class="actions">
      <button class="btn primary" id="imp-go">${ICON.get}Download</button>
      <button class="btn" id="imp-file">Choose file…</button>
    </div>
    <p class="muted small">Vesper checks the pack and fixes .zip files so Minecraft accepts them.</p>`);
  $('#imp-go').onclick = async () => {
    const url = $('#imp-url').value.trim();
    if (!url) { FX.shake($('#imp-url')); return $('#imp-url').focus(); }
    const info = await getFile({ url }, null, $('#imp-go'));
    if (info) { closeSheet(); show('library'); }
  };
  $('#imp-file').onclick = pickFile;
  if (focusLink) setTimeout(() => $('#imp-url') && $('#imp-url').focus(), 350);
}
async function pickFile() {
  try {
    const info = await invoke('import_pick');
    toast(`Added ${info.title}.`, false, 'ok');
    closeSheet();
    show('library');
  } catch (err) {
    if (!/cancel/i.test(String((err && err.message) || err))) fail(err);
  }
}
$('#import-btn').addEventListener('click', (e) => FX.plusMenu(e.currentTarget, isJava() ? [
  { label: 'Add packs or mods', icon: ICON.file, run: () => { show('library'); hzAdd($('#hz-add')); } },
  { label: 'Browse the library', icon: ICON.pack, run: () => show('discover') },
] : [
  { label: 'Paste a link', icon: ICON.link, run: () => importSheet(true) },
  { label: 'Choose a file', icon: ICON.file, run: pickFile },
]));
$('#import-btn2').addEventListener('click', () => importSheet());
// ---------- edition switch ----------
function setEd(ed, first = false) {
  state.ed = ed;
  store.set('ed', ed);
  document.documentElement.classList.toggle('ed-java', ed === 'java');
  $$('#edswitch button').forEach((b) => b.classList.toggle('on', b.dataset.ed === ed));
  $('#q').value = state.query = '';
  renderClasses();
  renderSort();
  if (ed !== 'java') refreshCount();
  else refreshBadge();
  search(true);
  if (ed === 'java') hzSearch(true);
  const page = $$('.page').find((p) => !p.hidden)?.dataset.page;
  if (!first && page === 'library') loadLibrary();
}
$('#edswitch').addEventListener('click', (e) => {
  const b = e.target.closest('[data-ed]');
  if (b && b.dataset.ed !== state.ed) { FX.haptic('select'); setEd(b.dataset.ed); }
});

// ---------- Java: Horizon (Minecraft: Java Edition in Rust, linked into the app) ----------
const HORIZON_URL = 'https://github.com/horizon-rust/horizon';
let horizon = null; // { available, ready, folder, running } from the app; null in a browser
let account = { signedIn: false }; // { signedIn, name, uuid, skin } from the app (never a token)
let build = null; // Build on this iPhone: { available, running, stage, fraction, message } from the app
let login = null; // { user_code, device_code, ... } while signing in
function accountHTML() {
  if (!window.__VESPER_APP__) return '';
  if (login) {
    return `<div class="card acc-card">
      <h3>Sign in with Microsoft</h3>
      <p class="muted small">On Microsoft's page, paste this code (it's already copied), sign in with the account that owns Minecraft: Java Edition, then tap <b>Done</b> to come back.</p>
      <div class="code-box fx-glow" style="font:700 28px/1.2 ui-monospace,monospace;letter-spacing:.12em;text-align:center;padding:10px 0">${esc(login.user_code)}</div>
      <div class="row gap wrap">
        <button class="btn primary grow" data-acc="open">Open Microsoft</button>
        <button class="btn sm" data-acc="cancel">Cancel</button>
      </div>
      <p class="small"><span class="fx-shimmer">Waiting for Microsoft…</span></p>
    </div>`;
  }
  if (account.signedIn) {
    return `<div class="card acc-card">
      <div class="row between"><div><h3>${esc(account.name || 'Player')}</h3><div class="muted small">Microsoft account · Java Edition</div></div>
      <button class="btn sm" data-acc="out">Sign out</button></div>
    </div>`;
  }
  return `<div class="card acc-card">
    <h3>Microsoft account</h3>
    <p class="muted small">Sign in to play as yourself, with your name and skin, and to join online servers. Without it you play offline.</p>
    <button class="btn primary" data-acc="in">Sign in with Microsoft</button>
  </div>`;
}
async function refreshAccount() {
  if (!window.__VESPER_APP__) return;
  try { account = await invoke('account_status'); } catch { account = { signedIn: false }; }
}
async function signIn() {
  const c = await invoke('account_login_start');
  login = c;
  renderHorizon();
  invoke('account_open_link', { code: c.user_code, url: c.verification_uri }).catch(() => {});
  try {
    account = await invoke('account_login_finish', { device_code: c.device_code, interval: c.interval, expires_in: c.expires_in });
    toast(`Signed in as ${account.name}.`, false, 'ok');
    login = null;
    invoke('account_close_link').catch(() => {});
    renderHorizon();
    FX.confetti($('.java-soon [data-hz="play"]') || $('.java-soon .acc-card'));
  } catch (e) {
    login = null;
    invoke('account_close_link').catch(() => {});
    renderHorizon();
    if (!/cancelled/i.test(String(e?.message || e))) { fail(e); FX.shake($('.java-soon .acc-card')); }
  }
}

function horizonHTML() {
  if (!horizon || !horizon.available) {
    return `<div class="card soon">
      <h3>Java Edition</h3>
      <p class="muted">This build of Vesper doesn't include <b>Horizon</b>, Minecraft: Java Edition rewritten in Rust. It runs as normal app code, without JIT, StikDebug or a VPN app.</p>
      <div class="row gap wrap">
        <button class="btn sm primary" data-soon="bedrock">Switch to Bedrock</button>
        <button class="btn sm" data-soon="horizon">Horizon on GitHub${FX.icons.arrow}</button>
      </div>
    </div>`;
  }
  if (!horizon.ready) {
    return `${accountHTML()}<div class="card soon">
      <h3>${horizon.old ? `Update to Minecraft ${esc(horizon.game)}` : 'Set up Java Edition'}</h3>
      ${horizon.old ? `<p class="small">Vesper now plays Minecraft ${esc(horizon.game)}, and your game files are for ${esc(horizon.old)}. Set up once more to play. Your worlds and settings are kept. Some mods may need an update first.</p>` : ''}
      <p class="muted">Java Edition runs on <b>Horizon</b>, Minecraft: Java Edition in Rust, with no JIT. It needs the game's resources, made once from Minecraft: Java Edition's own files.${build && build.available ? ' Build them on this iPhone, or get them from Vesper on a computer.' : ' Vesper on a computer makes them.'}</p>
      ${buildHTML()}
      ${build && build.available ? '<h4 class="hz-or">Or get them from a computer</h4>' : ''}
      <ol class="steps">
        <li><b>Prepare on your computer</b><span>Open Vesper, pick the Rust edition and press Play once.</span></li>
        <li><b>Send from your computer</b><span>There, open Settings › iPhone › Send to iPhone.</span></li>
        <li><b>Get it here</b><span>Tap Get from computer, pick it and enter the code it shows. Keep both on the same Wi-Fi.</span></li>
      </ol>
      <div class="row gap wrap">
        <button class="btn sm primary fx-glow" data-hz="receive">Get from computer</button>
        <button class="btn sm" data-hz="check">Check again</button>
        <button class="btn sm" data-hz="versions">Versions</button>
      </div>
      <p class="muted small">Or copy the files by hand into <b>Files › On My iPhone › Vesper › Horizon › resources</b>.</p>
    </div>`;
  }
  const acc = accountHTML();
  const busy = horizon.running || horizon.paused; // paused: Quit Game, the game waits on its title screen
  return `${acc}<div class="card soon">
    <h3>Java Edition</h3>
    <p class="muted small">${horizon.ended
      ? `${horizon.code ? `The game stopped (code ${esc(String(horizon.code))}). Tap <b>Show log</b> to see why.` : 'The game has closed.'} To play again, Vesper needs a fresh start: tap <b>Close Vesper</b>, then open it from your Home Screen. Your profile, mods and settings are kept.`
      : horizon.paused ? 'The game is waiting on its title screen. Tap <b>Play</b> to go back to it.'
      : `Java Edition ${horizon.running ? 'is starting. The game covers this screen once it has loaded.' : 'is ready. Saves, options and logs are in Files › Vesper › Horizon.'}`}</p>
    ${profiles ? `<button class="btn sm wide hz-prof" data-hz="profiles"${busy ? ' disabled' : ''}><span>Profile</span><b>${esc(profileName())}</b></button>` : ''}
    ${horizon.ended ? '<button class="btn primary wide" data-hz="exit">Close Vesper</button>'
      : `<button class="btn primary wide hz-play${horizon.running ? '' : ' fx-glow'}" data-hz="play"${horizon.running ? ' disabled' : ''}>${horizon.running ? 'Starting…' : account.signedIn ? 'Play' : 'Play offline'}</button>`}
    <div class="row gap wrap">
      ${account.signedIn ? `<button class="btn sm" data-hz="offline"${busy || horizon.ended ? ' disabled' : ''}>Play offline</button>` : ''}
      <button class="btn sm" data-hz="log">Show log</button>
      <button class="btn sm" data-hz="folder">Open folder</button>
      <button class="btn sm" data-hz="versions">Versions</button>
      <button class="btn sm" data-hz="tune"${busy ? ' disabled' : ''}>Settings for this device</button>
    </div>
    <label class="hz-size"><span>Touch controls size</span>
      <input type="range" min="60" max="160" step="5" value="${controlsSize}" data-hz-size${horizon.running ? ' disabled' : ''}>
      <b>${controlsSize}%</b></label>
    <button class="btn sm wide hz-ctl" data-hz="controls"${horizon.running ? ' disabled' : ''}>Edit touch controls</button>
  </div>`;
}
// Build on this iPhone: Vesper downloads Minecraft from Mojang and runs Horizon's preparer here (VesperJavaBuild.m).
const buildTitle = () => ({ java: 'Getting ready', download: 'Downloading from Mojang' })[build.stage] || 'Building on this iPhone';
function buildHTML() {
  if (!build || !build.available) return '';
  if (build.running) {
    const pct = Math.round((build.fraction || 0) * 100);
    return `<div class="hz-build">
      <div class="row between"><b>${buildTitle()}</b><span class="small muted">${pct}%</span></div>
      <div class="hz-bar"><i style="width:${pct}%"></i></div>
      <p class="small muted hz-build-msg">${esc(build.message || '')}</p>
      <p class="small muted hz-build-detail">${esc(build.detail || '')}</p>
      <p class="small"><b>Keep Vesper open.</b> The screen stays on by itself; plugging in helps.</p>
    </div>`;
  }
  return `<div class="hz-build">
    <p class="small muted">${build.stage === 'failed' ? `The last try stopped: ${esc(build.message || '')}` : 'Downloads the game files from Mojang and builds the resources here. It takes a while, about 10 to 30 minutes; keep Vesper open. The music downloads afterwards.'}</p>
    <button class="btn sm primary fx-glow" data-hz="build">${build.stage === 'failed' ? 'Try again' : 'Build on this iPhone'}</button>
  </div>`;
}
listen('build-progress', (ev) => {
  build = Object.assign(build || { available: true }, ev.payload, { running: true });
  const el = $('.java-soon .hz-build');
  if (!el || !el.querySelector('.hz-bar')) return renderHorizon();
  const pct = Math.round((build.fraction || 0) * 100);
  el.querySelector('.hz-bar i').style.width = `${pct}%`;
  el.querySelector('.row span').textContent = `${pct}%`;
  el.querySelector('.row b').textContent = buildTitle();
  if (build.message) el.querySelector('.hz-build-msg').textContent = build.message;
  el.querySelector('.hz-build-detail').textContent = build.detail || '';
});
async function startBuild() {
  if (!account.signedIn) {
    toast('Sign in with your Microsoft account first: the game files come from Mojang for your account.', true);
    return FX.shake($('.java-soon .acc-card'));
  }
  build = Object.assign(build || {}, { running: true, stage: 'download', fraction: 0, message: 'Starting…' });
  renderHorizon();
  FX.haptic('medium');
  try {
    await invoke('build_start');
    toast('Java Edition is ready.', false, 'ok');
    FX.haptic('success');
  } catch (e) {
    FX.haptic('error');
    logSheet('Building on this iPhone stopped', String((e && e.message) || e) + '\n\nThe whole log is in Files › Vesper › Horizon › logs › build-on-iphone.log.');
  }
  try { build = await invoke('build_status'); } catch { /* keep */ }
  await refreshHorizon();
  if (horizon && horizon.ready) FX.confetti($('.java-soon [data-hz="play"]'));
}
function renderHorizon() {
  $$('.java-soon').forEach((el) => (el.innerHTML = horizonHTML()));
}
async function refreshHorizon() {
  if (!window.__VESPER_APP__) return renderHorizon();
  try { horizon = await invoke('horizon_status'); } catch { horizon = null; }
  try { build = await invoke('build_status'); } catch { build = null; }
  try { profiles = await invoke('profiles_list'); } catch { profiles = null; }
  try { controlsSize = Math.round((await invoke('controls_size')).size * 100); } catch { /* keep */ }
  await refreshAccount();
  renderHorizon();
}
// The touch controls' size (percent), for the next game start.
let controlsSize = 100;
document.addEventListener('input', (e) => {
  const r = e.target.closest?.('[data-hz-size]');
  if (r) r.nextElementSibling.textContent = `${r.value}%`;
});
document.addEventListener('change', async (e) => {
  const r = e.target.closest?.('[data-hz-size]');
  if (!r) return;
  try {
    controlsSize = Math.round((await invoke('controls_size', { size: Number(r.value) / 100 })).size * 100);
    FX.haptic('light');
  } catch (err) { fail(err); }
});
// ---------- Java Edition profiles: separate game folders (worlds, options, mods, packs) ----------
let profiles = null;
const profileName = () => (profiles?.profiles.find((p) => p.id === profiles.current) || { name: 'Default' }).name;
function profileLine() {
  const el = $('#hz-prof-line');
  if (!el) return;
  el.hidden = !profiles || profiles.profiles.length < 2;
  el.innerHTML = profiles ? `For the profile <b>${esc(profileName())}</b>. <a href="#" data-hz="profiles">Change</a>` : '';
}
async function profilesSheet() {
  let renaming = null; // a profile id while its new name is being typed
  let deleting = null; // a profile id after the first tap on Delete
  const draw = () => {
    const name = $('#pf-name')?.value || '';
    openSheet(`<h2>Profiles</h2>
      <p class="muted small">Each profile is its own game: worlds, options, mods and packs. A new one starts with the controls and settings of the one you're using. Play uses the one that's ticked.</p>
      <div class="list">${profiles.profiles.map((p) => `<div class="prof-row">
        <button class="btn wide${p.id === profiles.current ? ' primary' : ''}" data-pf="pick" data-id="${esc(p.id)}">${p.id === profiles.current ? '✓ ' : ''}${esc(p.name)}<small>${p.worlds} world${p.worlds === 1 ? '' : 's'} · ${p.mods} mod${p.mods === 1 ? '' : 's'}</small></button>
        <button class="btn sm" data-pf="ren" data-id="${esc(p.id)}">Rename</button>
        <button class="btn sm danger" data-pf="del" data-id="${esc(p.id)}">${p.id === 'default' ? (deleting === p.id ? 'Reset for good?' : 'Reset') : deleting === p.id ? 'Delete for good?' : 'Delete'}</button>
      </div>`).join('')}</div>
      ${deleting ? `<p class="small" style="color:var(--danger)">${deleting === 'default'
        ? `Resetting <b>${esc(profiles.profiles.find((p) => p.id === 'default')?.name || 'Default')}</b> deletes its worlds, options, mods and packs; it stays, empty.`
        : `Deleting <b>${esc(profiles.profiles.find((p) => p.id === deleting)?.name || '')}</b> deletes its worlds, options, mods and packs.`} This can't be undone. Tap again to go ahead.</p>` : ''}
      <input type="text" id="pf-name" maxlength="32" placeholder="${renaming ? 'New name' : 'New profile name'}" autocapitalize="words">
      <button class="btn primary wide" data-pf="${renaming ? 'save' : 'new'}">${renaming ? 'Save name' : 'New profile'}</button>
      ${renaming ? '<button class="btn wide" data-pf="cancel">Cancel</button>' : ''}`);
    const input = $('#pf-name');
    input.value = renaming && !name ? profiles.profiles.find((p) => p.id === renaming)?.name || '' : name;
    $('#sheet-body').onclick = act;
  };
  const changed = (list, msg) => {
    profiles = list;
    renderHorizon();
    profileLine();
    hzLoadInstalled();
    if (msg) toast(msg, false, 'ok');
  };
  const act = async (e) => {
    const b = e.target.closest('[data-pf]');
    if (!b) return;
    const id = b.dataset.id;
    const k = b.dataset.pf;
    try {
      if (k !== 'del') deleting = null;
      if (k === 'pick') { changed(await invoke('profiles_select', { id }), `Playing with ${profileName()}.`); return closeSheet(); }
      if (k === 'ren') { renaming = id; $('#pf-name').value = ''; return draw(); }
      if (k === 'cancel') { renaming = null; $('#pf-name').value = ''; return draw(); }
      if (k === 'del') {
        if (deleting !== id) { deleting = id; FX.haptic('warning'); return draw(); }
        deleting = null;
        changed(await invoke('profiles_remove', { id }), id === 'default' ? 'Profile reset.' : 'Profile deleted.');
        return draw();
      }
      const name = $('#pf-name').value.trim();
      if (!name) { FX.shake($('#pf-name')); return $('#pf-name').focus(); }
      if (k === 'save') { changed(await invoke('profiles_rename', { id: renaming, name }), 'Renamed.'); renaming = null; $('#pf-name').value = ''; return draw(); }
      if (k === 'new') { changed(await invoke('profiles_create', { name }), `Made ${name}. Play uses it now.`); return closeSheet(); }
    } catch (err) { fail(err); FX.shake(b); }
  };
  if (!profiles) { try { profiles = await invoke('profiles_list'); } catch (e) { return fail(e); } }
  draw();
}

// ---------- Versions: the Minecraft version Java Edition plays, and what building on this iPhone keeps ----------
const bytes = (b) => (b >= 1 << 30 ? (b / (1 << 30)).toFixed(1) + ' GB' : size(b));
async function versionsSheet() {
  let v = null;
  let sure = null; // 'resources' or 'build' after the first tap on Delete
  const row = (k, title, sub) => `<div class="ver-row"><div><b>${title}</b><small>${sub}</small></div>
    <button class="btn sm danger" data-vs="${k}">${sure === k ? 'Delete for good?' : 'Delete'}</button></div>`;
  const draw = () => {
    const name = v?.resources ? `Minecraft ${esc(v.resources.version || '')}`.trim() : '';
    openSheet(`<h2>Versions</h2>
      <p class="muted small">Java Edition plays one Minecraft version, from resources made from the game's own files. Deleting them frees the space; to play again, build them on this iPhone or get them from a computer. Profiles, worlds and mods stay.</p>
      ${!v ? '<p class="muted small">Adding up sizes…</p>' : `<div class="list">
        ${v.resources ? row('resources', name, `Resources · ${bytes(v.resources.size)}`)
          : `<p class="muted small">${v.packed ? 'This copy of Vesper carries its own resources; they go with the app.' : 'No version here yet.'}</p>`}
        ${v.build ? row('build', 'Build files', `Java and downloads kept for building on this iPhone · ${bytes(v.build)}`) : ''}
      </div>`}
      ${sure ? `<p class="small" style="color:var(--danger)">${sure === 'resources'
        ? `Java Edition can't start without ${name} until you build or get it again.`
        : 'The next build sets up Java and downloads the game files again.'} Tap again to delete.</p>` : ''}`);
    $('#sheet-body').onclick = act;
  };
  const act = async (e) => {
    const b = e.target.closest('[data-vs]');
    if (!b) return;
    const k = b.dataset.vs;
    if (sure !== k) { sure = k; FX.haptic('warning'); return draw(); }
    sure = null;
    try {
      if (k === 'resources') {
        horizon = await invoke('horizon_delete_resources');
        toast(`Deleted ${v.resources.version ? 'Minecraft ' + v.resources.version : 'the resources'}.`, false, 'ok');
        renderHorizon();
      } else {
        await invoke('build_delete_files');
        toast('Build files deleted.', false, 'ok');
      }
      v = await invoke('horizon_versions');
      draw();
    } catch (err) { fail(err); FX.shake(b); draw(); }
  };
  draw();
  try { v = await invoke('horizon_versions'); } catch (e) { return fail(e); }
  draw();
}

// ---------- Horizon's mod library (Java mode) ----------
const HZ_GROUPS = [['vesper', 'Vesper'], ['mods', 'Mods'], ['shaders', 'Shaders'], ['native', 'Native']];
const HZ_SORTS = [['relevance', 'Popular'], ['downloads', 'Most downloaded'], ['stars', 'Most stars'], ['updated', 'Recently updated'], ['name', 'Name']];
const HZ_KIND = { mod: 'Mod', 'native-mod': 'Native mod', resourcepack: 'Resource pack', shader: 'Shader', shaderpack: 'Shader pack', datapack: 'Data pack' };
const hzOwn = (p) => p.id.startsWith('file:'); // the player's own file
const HZ_INTRO = {
  vesper: "Vesper's own mods, made for playing on a touch screen. They're built into the app: turn any on, and it works from the next game start.",
  shaders: "Iris shader packs from Modrinth. They're heavy on a phone: start with a light one like MakeUp Ultra Fast. One is on at a time. If the game won't start with a pack on, turn it off here.",
};
const hz = { group: 'vesper', sort: 'relevance', query: '', offset: 0, total: 0, hits: [], seq: 0, installed: [] };

function hzRenderControls() {
  $('#hz-groups').innerHTML = HZ_GROUPS.map(([k, n]) => `<button class="chip ${k === hz.group ? 'on' : ''}" data-g="${k}">${n}</button>`).join('');
  $('#hz-sort span').textContent = HZ_SORTS.find(([v]) => v === hz.sort)[1];
  $('#hz-sort').hidden = hz.group === 'vesper'; // ten mods, by name
}
// Installable here: a download, or a native mod already compiled into the game (switched on, not downloaded).
const hzCan = (p) => p.support === 'ok' || p.support === 'built-in';
function hzWhy(p) {
  return { native: "Native mods are compiled into the game on iPhone; this one isn't in this version of Vesper (it patches the game, its license doesn't allow it, or it doesn't build for iPhone).", code: 'Has code the game no longer runs.',
    version: 'No version for this game yet.', other: "Vesper can't install this kind yet." }[p.support] || '';
}
function hzButton(p, i, where) {
  if (!hzCan(p) && !p.installed) return `<button class="btn sm grow" disabled>${p.support === 'native' ? 'Not on iPhone' : 'Unavailable'}</button>`;
  if (p.update) return `<button class="btn primary sm grow" data-hz-act="install" data-i="${i}" data-w="${where}">${ICON.get}Update to ${esc(p.version)}</button>`;
  if (p.installed) {
    if (p.on !== undefined) return `<button class="btn sm grow" data-hz-act="toggle" data-i="${i}" data-w="${where}" aria-pressed="${p.on}"><span class="hz-sw${p.on ? ' on' : ''}"></span>${p.on ? 'On' : 'Off'}</button>`;
    return `<button class="btn sm grow" disabled>Installed · pick it in the game</button>`;
  }
  if (p.support === 'built-in') return `<button class="btn primary sm grow" data-hz-act="install" data-i="${i}" data-w="${where}">Turn on</button>`;
  return `<button class="btn primary sm grow" data-hz-act="install" data-i="${i}" data-w="${where}">${ICON.get}Get${p.size ? ' · ' + size(p.size) : ''}</button>`;
}
function hzItemHTML(p, i, where) {
  const tags = [`<span class="tag">${esc(HZ_KIND[p.kind] || p.kind)}</span>`];
  if (p.installed) tags.push('<span class="tag ok">Installed</span>');
  if (p.support === 'native') tags.push('<span class="tag warn">Not on iPhone</span>');
  if (p.vesper) tags.push('<span class="tag vesper">Made for touch</span>');
  else if (p.support === 'built-in' && !p.installed) tags.push('<span class="tag ok">Built in</span>');
  const sub = where === 'lib'
    ? (p.version ? `Version ${esc(p.version)}` : esc(HZ_KIND[p.kind] || ''))
    : `${esc((p.authors || []).join(', '))}${p.downloads ? ` · ${num(p.downloads)} downloads` : ''}${p.updated ? ' · ' + ago(p.updated) : ''}`;
  const why = !hzCan(p) && !p.installed ? `<div class="desc muted small">${esc(hzWhy(p))}</div>` : '';
  return `<article class="item" data-i="${i}" data-w="${where}">
    ${p.icon ? `<img class="ic" src="${esc(p.icon)}" alt="" loading="lazy">` : `<div class="ic">${ICON.pack}</div>`}
    <div class="meta">
      <div class="name">${esc(p.name || p.title)}</div>
      <div class="sub">${sub}</div>
      <div class="desc">${esc(p.summary || '')}</div>${why}
      <div class="tags">${tags.join('')}</div>
    </div>
    <div class="actions">${hzButton(p, i, where)}${where === 'lib' ? `<button class="btn sm" data-hz-act="remove" data-i="${i}" data-w="lib">Remove</button>` : ''}${hzOwn(p) ? '' : `<button class="btn sm" data-hz-act="info" data-i="${i}" data-w="${where}" aria-label="Details">${ICON.more}</button>`}</div>
  </article>`;
}
async function hzSearch(reset) {
  if (!isJava()) return;
  const seq = ++hz.seq;
  if (reset) {
    hz.offset = 0;
    hz.hits = [];
    $('#hz-results').innerHTML = '<div class="skel"></div>'.repeat(4);
    $('#hz-more').hidden = true;
  }
  $('#hz-more').disabled = true;
  try {
    const r = await invoke('hzmods_search', { query: hz.query, group: hz.group, sort: hz.sort, offset: hz.offset });
    if (seq !== hz.seq) return;
    const from = hz.hits.length;
    hz.hits.push(...r.hits);
    hz.total = r.total || 0;
    hz.offset += r.hits.length;
    const list = $('#hz-results');
    FX.digits($('#hz-count'), hz.total ? `${num(hz.total)} ${hz.group === 'shaders' ? 'packs' : hz.group === 'vesper' ? "of Vesper's mods" : 'mods'}` : '');
    const intro = hz.query ? '' : HZ_INTRO[hz.group] || '';
    if (!hz.hits.length) {
      list.innerHTML = `<div class="empty">${ICON.empty}<b>Nothing found</b><span class="small">Try other words, or another group.</span></div>`;
    } else if (from === 0) {
      list.innerHTML = (intro ? `<p class="muted small hz-intro">${intro}</p>` : '')
        + hz.hits.map((p, i) => hzItemHTML(p, i, 'disc')).join('');
      FX.reveal(list);
    } else {
      list.insertAdjacentHTML('beforeend', hz.hits.slice(from).map((p, i) => hzItemHTML(p, from + i, 'disc')).join(''));
      FX.reveal(list, from);
    }
    $('#hz-more').hidden = hz.hits.length >= hz.total;
  } catch (e) {
    if (seq !== hz.seq) return;
    $('#hz-results').innerHTML = `<div class="empty">${ICON.empty}<b>Couldn't reach the mod library</b><span class="small">${esc(e)}</span><button class="btn sm" id="hz-retry">Try again</button></div>`;
    $('#hz-retry').onclick = () => hzSearch(true);
  } finally {
    $('#hz-more').disabled = false;
  }
}
async function hzLoadInstalled() {
  if (!isJava()) return;
  try { hz.installed = await invoke('hzmods_installed'); } catch (e) { return fail(e); }
  const el = $('#hz-installed');
  el.innerHTML = hz.installed.length
    ? hz.installed.map((p, i) => hzItemHTML({ ...p, name: p.title, installed: true, support: 'ok' }, i, 'lib')).join('')
    : `<div class="empty">${ICON.empty}<b>No mods yet</b><span class="small">Get mods and packs from the mod library in Discover, or add your own above.</span><button class="btn primary sm" id="hz-go">Browse mods</button></div>`;
  FX.reveal(el);
  profileLine();
  $('#hz-update-all').hidden = !hz.installed.some((p) => p.update);
  const go = $('#hz-go');
  if (go) go.onclick = () => show('discover');
}
const hzEntry = (b) => (b.dataset.w === 'lib' ? { ...hz.installed[+b.dataset.i], name: hz.installed[+b.dataset.i]?.title } : hz.hits[+b.dataset.i]);
function hzReplace(id, fresh) {
  hz.hits = hz.hits.map((h) => (h.id === id ? { ...h, ...fresh } : h));
  $$('#hz-results .item').forEach((el) => {
    const i = +el.dataset.i;
    if (hz.hits[i] && hz.hits[i].id === id) el.outerHTML = hzItemHTML(hz.hits[i], i, 'disc');
  });
}
async function hzInstall(p, btn) {
  const was = btn ? btn.innerHTML : '';
  if (btn) { btn.disabled = true; btn.innerHTML = 'Checking…'; }
  try {
    const fresh = await invoke('hzmods_install', { id: p.id });
    FX.haptic('success');
    toast(p.support === 'built-in' ? `${p.name} is on from the next start of the game.`
      : `${p.name} is installed${fresh.on === false ? '. Turn it on to use it' : fresh.on ? ' and on' : '. Pick it in the game under Options'}.`, false, 'ok');
    hzReplace(p.id, fresh);
    if (!$('#hz-installed').closest('.page').hidden) hzLoadInstalled();
  } catch (e) {
    if (btn) { btn.disabled = false; btn.innerHTML = was; FX.shake(btn); }
    fail(e);
  }
}
async function hzInfo(p) {
  openSheet(`<h2>${esc(p.name)}</h2><div class="skel"></div>`);
  let d;
  try { d = await invoke('hzmods_project', { id: p.id }); } catch (e) { closeSheet(); return fail(e); }
  const facts = [HZ_KIND[d.kind] || d.kind, d.version && `Version ${d.version}`, d.size && size(d.size), d.license, d.signed && 'Signed by its author'].filter(Boolean);
  openSheet(`<div class="head">${d.icon ? `<img src="${esc(d.icon)}" alt="">` : `<div class="ic">${ICON.pack}</div>`}<div><h2>${esc(d.name)}</h2><div class="muted small">${esc((d.authors || []).join(', '))}</div></div></div>
    <div class="tags">${facts.map((f) => `<span class="tag">${esc(f)}</span>`).join('')}</div>
    ${!hzCan(d) && !d.installed ? `<p class="muted small">${esc(hzWhy(d))}</p>` : ''}
    ${d.support === 'built-in' ? '<p class="muted small">Built into this version of Vesper: turning it on takes effect the next time the game starts. It updates with the app.</p>' : ''}
    <div class="hz-desc">${esc(d.description || d.summary || '')}</div>
    ${d.changelog ? `<h3>What's new</h3><div class="hz-desc muted">${esc(d.changelog)}</div>` : ''}
    <div class="actions">${d.support === 'built-in' && !d.installed ? '<button class="btn primary wide" id="hz-sheet-get">Turn on</button>'
      : d.support === 'ok' && (!d.installed || d.update) ? `<button class="btn primary wide" id="hz-sheet-get">${ICON.get}${d.update ? 'Update' : 'Get'}${d.size ? ' · ' + size(d.size) : ''}</button>` : ''}
      <div class="row gap wrap">${d.page ? `<button class="btn sm" id="hz-sheet-page">Library page${FX.icons.arrow}</button>` : ''}${d.source ? `<button class="btn sm" id="hz-sheet-src">Source${FX.icons.arrow}</button>` : ''}</div></div>`);
  const get = $('#hz-sheet-get');
  if (get) get.onclick = async () => { await hzInstall(d, get); closeSheet(); };
  const page = $('#hz-sheet-page');
  if (page) page.onclick = () => openUrl(d.page);
  const src = $('#hz-sheet-src');
  if (src) src.onclick = () => openUrl(d.source);
}
$('#hz-groups').addEventListener('click', (e) => {
  const b = e.target.closest('.chip');
  if (!b || b.dataset.g === hz.group) return;
  hz.group = b.dataset.g;
  FX.haptic('select');
  hzRenderControls();
  hzSearch(true);
});
let hzTimer;
$('#hz-q').addEventListener('input', (e) => {
  clearTimeout(hzTimer);
  hzTimer = setTimeout(() => { hz.query = e.target.value; hzSearch(true); }, 300);
});
$('#hz-q').addEventListener('keydown', (e) => { if (e.key === 'Enter') e.target.blur(); });
$('#hz-sort').addEventListener('click', async (e) => {
  const v = await FX.menu(e.currentTarget, HZ_SORTS, hz.sort);
  if (v && v !== hz.sort) { hz.sort = v; hzRenderControls(); hzSearch(true); }
});
$('#hz-more').addEventListener('click', () => hzSearch(false));
$('#hz-update-all').addEventListener('click', async (e) => {
  const b = e.currentTarget;
  b.disabled = true;
  try {
    const r = await invoke('hzmods_update_all');
    toast(r.error ? `Updated ${r.updated}. ${r.error}` : `Updated ${r.updated}.`, !!r.error, r.error ? '' : 'ok');
  } catch (err) { fail(err); }
  b.disabled = false;
  hzLoadInstalled();
});
document.addEventListener('click', async (e) => {
  const b = e.target.closest('[data-hz-act]');
  if (!b) return;
  const p = hzEntry(b);
  if (!p) return;
  const act = b.dataset.hzAct;
  if (act === 'info') return hzInfo(p);
  if (act === 'install') return hzInstall(p, b);
  if (act === 'toggle') {
    try {
      const r = await invoke('hzmods_toggle', { id: p.id });
      FX.haptic('select');
      if (b.dataset.w === 'lib') { hz.installed[+b.dataset.i].on = r.on; } else { hzReplace(p.id, { on: r.on }); }
      b.setAttribute('aria-pressed', r.on);
      b.innerHTML = `<span class="hz-sw${r.on ? ' on' : ''}"></span>${r.on ? 'On' : 'Off'}`;
      // One shader pack at a time: the one that was on is off now.
      if (p.kind === 'shaderpack' && r.on) {
        if (b.dataset.w === 'lib') hzLoadInstalled();
        else hz.hits.filter((h) => h.id !== p.id && h.on && h.id.startsWith('modrinth:')).forEach((h) => hzReplace(h.id, { on: false }));
      }
      toast(`${p.name} is ${r.on ? 'on' : 'off'} the next time the game starts.`);
    } catch (err) { fail(err); }
    return;
  }
  if (act === 'remove') {
    try {
      await invoke('hzmods_remove', { id: p.id });
      toast(`Removed ${p.name}.`);
      hzReplace(p.id, { installed: false, update: false, on: undefined });
      hzLoadInstalled();
    } catch (err) { fail(err); }
  }
});
hzRenderControls();

// The player's own packs and mods, from the Files app (VesperHorizonMods import:).
async function hzAdd(btn) {
  btn.disabled = true;
  try {
    const { added, errors } = await invoke('hzmods_import');
    if (added.length) FX.haptic('success');
    const pick = added.some((a) => a.kind === 'resourcepack') ? ' Turn texture packs on in the game: Options › Resource Packs.'
      : added.some((a) => a.kind === 'shaderpack') ? ' Turn it on below.'
        : added.some((a) => a.kind === 'shader') ? ' Pick it in the game: Options › Shader Packs.' : '';
    const done = !added.length ? '' : `Added ${added.length === 1 ? added[0].title : `${added.length} files`}.${pick}`;
    if (errors.length) openSheet(`<h2>${added.length ? 'Not everything was added' : "Couldn't add it"}</h2>${done ? `<p>${esc(done)}</p>` : ''}${errors.map((e) => `<p class="muted">${esc(e)}</p>`).join('')}`);
    else toast(done, false, 'ok');
    await hzLoadInstalled();
  } catch (e) {
    if (!/cancel/i.test(String((e && e.message) || e))) fail(e);
  } finally { btn.disabled = false; }
}
$('#hz-add').addEventListener('click', (e) => hzAdd(e.currentTarget));
$('#hz-folder').addEventListener('click', () => invoke('hzmods_folder').catch(fail));

// ---------- Horizon's log, for a bug report ----------
function logSheet(title, text) {
  openSheet(`<h2>${esc(title)}</h2>
    <p class="muted small">Screenshot this or tap Copy, and send it with your bug report. The full logs are in Files › Vesper › Horizon › logs.</p>
    <pre class="log">${esc(text || '')}</pre>
    <button class="btn wide" id="log-copy">Copy</button>`);
  $('#log-copy').onclick = async () => {
    try { await navigator.clipboard.writeText(text || ''); toast('Copied.', false, 'ok'); } catch { toast('Copy failed: select the text instead.', true); }
  };
}
listen('horizon-paused', () => refreshHorizon());
listen('horizon-ended', async (ev) => {
  await refreshHorizon();
  // 0: the player quit the game. Anything else: it stopped on its own, so show why.
  if (ev.payload.code) logSheet(`The game stopped (code ${ev.payload.code})`, ev.payload.log);
  else toast('The game has closed. Close Vesper and open it again to play again.');
});

// ---------- Get from computer (desktop Vesper: Settings › iPhone › Send to iPhone) ----------
const mbs = (n) => `${Math.round(n / 1048576)} MB`;
async function receiveSheet() {
  let computers = [];
  let pick = null;
  let busy = false;
  openSheet(`<h2>Get from computer</h2>
    <p class="muted small">On your computer, Vesper shows a code under <b>Settings › iPhone › Send to iPhone</b>. iOS may ask to find devices on your network: allow it.</p>
    <div id="sh-list" class="list"><p class="small"><span class="fx-shimmer">Looking for computers on this Wi-Fi…</span></p></div>
    <input type="text" id="sh-addr" placeholder="Not listed? Type the address it shows" autocapitalize="off" autocorrect="off" inputmode="url">
    <input type="text" id="sh-code" placeholder="6-digit code" inputmode="numeric" autocomplete="one-time-code" maxlength="6" style="font:700 22px/1.2 ui-monospace,monospace;letter-spacing:.2em;text-align:center">
    <div class="bar" id="sh-bar" hidden><i style="width:0%"></i></div>
    <p class="small muted" id="sh-state"></p>
    <button class="btn primary wide" id="sh-go">Receive</button>`);
  const list = $('#sh-list');
  const draw = () => {
    if (!list.isConnected) return;
    list.innerHTML = computers.length
      ? computers.map((c, i) => `<button class="btn wide${pick && pick.host === c.host && pick.port === c.port ? ' primary' : ''}" data-pc="${i}">${esc(c.name)}</button>`).join('')
      : '<p class="small"><span class="fx-shimmer">Looking for computers on this Wi-Fi…</span></p>';
  };
  const unFound = await listen('share-found', (ev) => {
    computers = Array.isArray(ev.payload) ? ev.payload : [];
    if (computers.length === 1 && !pick) pick = computers[0];
    draw();
  });
  const unProg = await listen('share-progress', (ev) => {
    const { got, total } = ev.payload;
    const bar = $('#sh-bar');
    if (!bar) return;
    bar.hidden = false;
    bar.firstElementChild.style.width = total > 0 ? `${Math.round((got / total) * 100)}%` : '0%';
    $('#sh-state').textContent = total > 0 ? `Receiving… ${mbs(got)} of ${mbs(total)}` : `Receiving… ${mbs(got)}`;
  });
  sharing = { close: () => { unFound(); unProg(); invoke('share_stop_browse').catch(() => {}); if (busy) toast('Still receiving in the background. Keep Vesper open.', false, 'busy'); } };
  invoke('share_browse').catch(() => {});
  list.addEventListener('click', (e) => {
    const b = e.target.closest('[data-pc]');
    if (!b) return;
    pick = computers[+b.dataset.pc];
    $('#sh-addr').value = '';
    FX.haptic('select');
    draw();
  });
  $('#sh-code').addEventListener('input', (e) => { e.target.value = e.target.value.replace(/\D/g, '').slice(0, 6); });
  $('#sh-go').onclick = async () => {
    if (busy) return;
    const typed = $('#sh-addr').value.trim().replace(/^https?:\/\//, '').replace(/\/.*$/, '');
    const m = typed.match(/^(.+):(\d{1,5})$/);
    const to = m ? { host: m[1], port: Number(m[2]) } : pick;
    const code = $('#sh-code').value;
    if (!to) { FX.shake($('#sh-addr')); $('#sh-state').textContent = typed ? 'Type the address with its port, like 192.168.1.20:53111.' : 'Pick your computer, or type the address it shows.'; return; }
    if (code.length !== 6) { FX.shake($('#sh-code')); return $('#sh-code').focus(); }
    busy = true;
    const go = $('#sh-go');
    go.disabled = true;
    FX.swap(go, '<span class="fx-shimmer">Connecting…</span>');
    try {
      const r = await invoke('share_receive', { host: to.host, port: to.port, code });
      busy = false;
      toast(`Received ${Number(r.files).toLocaleString()} files. Java Edition is ready.`, false, 'ok');
      FX.haptic('success');
      closeSheet();
      await refreshHorizon();
      FX.confetti($('.java-soon [data-hz="play"]'));
    } catch (e) {
      busy = false;
      if (!go.isConnected) return fail(e);
      go.disabled = false;
      FX.swap(go, 'Try again');
      $('#sh-state').textContent = String((e && e.message) || e);
      FX.shake(go);
      FX.haptic('error');
    }
  };
}
document.addEventListener('click', async (e) => {
  const s = e.target.closest('[data-soon]');
  if (s) {
    if (s.dataset.soon === 'horizon') return openUrl(HORIZON_URL);
    closeSheet();
    return setEd('bedrock');
  }
  const ab = e.target.closest('[data-acc]');
  if (ab) {
    const act = ab.dataset.acc;
    try {
      if (act === 'in') { ab.disabled = true; await signIn(); }
      else if (act === 'open') await invoke('account_open_link', { code: login ? login.user_code : '', url: login ? login.verification_uri : '' });
      else if (act === 'cancel') await invoke('account_login_cancel');
      else if (act === 'out') { account = await invoke('account_sign_out'); renderHorizon(); toast('Signed out.'); }
    } catch (err) { ab.disabled = false; fail(err); }
    return;
  }
  const b = e.target.closest('[data-hz]');
  if (!b) return;
  const act = b.dataset.hz;
  try {
    if (act === 'receive') {
      return receiveSheet();
    } else if (act === 'build') {
      return startBuild();
    } else if (act === 'tune') {
      const r = await invoke('horizon_tune');
      FX.haptic('success');
      toast({ low: 'Set for a 3 GB device: render distance 6, light effects.', medium: 'Set for this device: render distance 8, balanced effects.',
        high: 'Set for this device: render distance 12, full effects.' }[r.tier] + ` For ${profileName()}; change any of it in the game's Options.`, false, 'ok');
      return;
    } else if (act === 'exit') {
      FX.haptic('medium');
      return await invoke('app_exit');
    } else if (act === 'profiles') {
      e.preventDefault();
      return profilesSheet();
    } else if (act === 'versions') {
      return versionsSheet();
    } else if (act === 'controls') {
      // A screen of its own, in landscape (VesperControlsEditor.m); also in the game, from any menu.
      FX.haptic('light');
      return await invoke('controls_edit');
    } else if (act === 'log') {
      const r = await invoke('horizon_log');
      return logSheet('Horizon log', r.text);
    } else if (act === 'check') {
      await refreshHorizon();
      const ok = !!(horizon && horizon.ready);
      toast(ok ? 'Resources found. Ready to play.' : 'No resources yet: Horizon/resources needs horizon-resources.json.', !ok, ok ? 'ok' : '');
    } else if (act === 'folder') {
      await invoke('horizon_reveal');
    } else if (act === 'play' || act === 'offline') {
      b.disabled = true;
      b.dataset.label = b.innerHTML;
      FX.haptic('medium');
      FX.swap(b, '<span class="fx-shimmer">Starting…</span>');
      const r = await invoke('horizon_play', { offline: act === 'offline' });
      toast(r && r.resumed ? 'Back to the game…' : r && r.online ? `Starting Java Edition as ${r.name}…` : 'Starting Java Edition offline…', false, 'busy');
      setTimeout(refreshHorizon, 900);
    }
  } catch (err) {
    b.disabled = false;
    if (b.dataset.label) FX.swap(b, b.dataset.label);
    fail(err);
    FX.shake(b);
  }
});
refreshHorizon();
document.addEventListener('visibilitychange', () => { if (!document.hidden && isJava()) refreshHorizon(); });

// ---------- sky ----------
(() => {
  const c = $('#sky');
  const g = c.getContext('2d');
  let stars = [], w, h, dpr;
  const size = () => {
    dpr = Math.min(window.devicePixelRatio || 1, 2);
    w = c.width = innerWidth * dpr;
    h = c.height = innerHeight * dpr;
    stars = Array.from({ length: Math.round((innerWidth * innerHeight) / 5200) }, () => ({
      x: Math.random() * w, y: Math.random() * h * 0.75, r: (Math.random() * 1.1 + 0.3) * dpr, p: Math.random() * 6.28, s: 0.4 + Math.random() * 1.2,
    }));
  };
  size();
  addEventListener('resize', size);
  const reduce = matchMedia('(prefers-reduced-motion: reduce)').matches;
  const frame = (t) => {
    g.clearRect(0, 0, w, h);
    for (const s of stars) {
      const a = 0.35 + 0.45 * Math.sin(s.p + (t / 1000) * s.s);
      g.globalAlpha = Math.max(0.08, a);
      g.fillStyle = '#d9d3ff';
      g.beginPath();
      g.arc(s.x, s.y, s.r, 0, 6.283);
      g.fill();
    }
    if (!reduce && !document.hidden) requestAnimationFrame(frame);
  };
  requestAnimationFrame(frame);
  document.addEventListener('visibilitychange', () => { if (!document.hidden && !reduce) requestAnimationFrame(frame); });
})();

// ---------- start ----------
FX.tilt($('#results'), '.item');
FX.tilt($('#library'), '.item');
FX.liftGroup(document, '.chip');
FX.liftGroup(document, '.shots img');
FX.arrows(document);
setupNativeBar();
setEd(state.ed, true);
refreshCount();
invoke('app_info').then((i) => ($('#about').textContent = `Vesper ${i.version} · not affiliated with Mojang or Microsoft`)).catch(() => {});

// iOS lets no app replace itself, so a newer Vesper-x.y.z.ipa on GitHub shows a bar at the top, and Update hands it
// to the signing app that installs it (VesperHomeViewController.m). Hiding the bar hides that version only.
const SIGNERS = { sidestore: 'SideStore', altstore: 'AltStore', feather: 'Feather', ksign: 'KSign' };
const REPO = 'https://github.com/Vesper-CO/vesper/releases/latest/download/apps.json';
let update = { tools: [] };

function updateSheet() {
  const u = update, used = store.get('signer');
  const tools = [...u.tools].sort((x, y) => (y === used) - (x === used));
  openSheet(`<h2>Update to ${esc(u.latest)}</h2>
    <p class="muted small">Use the app you installed Vesper with, and the same Apple ID or certificate. Then it goes over this one and your worlds stay. A different one makes a second, empty Vesper.</p>
    <div class="actions">
      ${tools.map((t, i) => `<button class="btn ${i ? '' : 'primary '}wide" data-up="tool" data-t="${t}">Update with ${SIGNERS[t]}</button>`).join('')}
      <button class="btn ${tools.length ? '' : 'primary '}wide" data-up="file">Another signing app${u.size ? ' · ' + size(u.size) : ''}</button>
      <p class="muted small" id="up-note">Another signing app: Vesper downloads the file, checks it, and you pick ESign, KSign or any other app in the share sheet.</p>
      <button class="btn sm" data-up="web">I use a computer (Sideloadly)</button>
    </div>
    <p class="muted small">Tip: add Vesper's repo to your signing app once, and new versions show up there with an update button. It's on the Guide tab.</p>`);
  $('#sheet-body').onclick = async (e) => {
    const b = e.target.closest('[data-up]');
    if (!b) return;
    const act = b.dataset.up;
    if (act === 'web') return openUrl(u.page);
    if (act === 'tool') {
      store.set('signer', b.dataset.t);
      return invoke('update_with', { tool: b.dataset.t, action: 'install', ipa: u.ipa }).then(closeSheet, fail);
    }
    b.disabled = true;
    const note = $('#up-note');
    const un = await listen('update-progress', ({ payload: p }) => { note.textContent = `${size(p.got)} of ${size(p.total || u.size)}. Keep Vesper open.`; });
    try {
      note.textContent = 'Starting the download.';
      const r = await invoke('update_file', { ipa: u.ipa, sha256: u.sha256 });
      note.textContent = r.completed ? 'Now sign and install it in that app, over this Vesper.' : 'Pick your signing app in the share sheet to go on.';
    } catch (err) { note.textContent = String(err?.message || err); }
    un();
    b.disabled = false;
  };
}

// Guide tab: Vesper's repo, for any signing app that takes one.
function renderRepo() {
  const el = $('#repo-tools');
  if (!el) return;
  el.innerHTML = update.tools.map((t) => `<button class="btn sm" data-repo="${t}">Add to ${SIGNERS[t]}</button>`).join('') + '<button class="btn sm" data-repo="copy">Copy the link</button>';
  el.onclick = async (e) => {
    const t = e.target.closest('[data-repo]')?.dataset.repo;
    if (t === 'copy') { try { await navigator.clipboard.writeText(REPO); toast('Copied.', false, 'ok'); } catch { toast('Copy failed. The link is on the line above.', true); } }
    else if (t) invoke('update_with', { tool: t, action: 'source' }).catch(fail);
  };
}

async function checkUpdate() {
  renderRepo();
  let u;
  try { u = await invoke('app_update'); } catch { return; }
  if (!u) return;
  update = { ...u, tools: (u.tools || []).filter((t) => SIGNERS[t]) };
  renderRepo();
  if (!u.newer) return;
  const about = $('#about');
  if (about) about.textContent = `Vesper ${u.current} · Vesper ${u.latest} is out · not affiliated with Mojang or Microsoft`;
  const bar = $('#update');
  if (!bar || store.get('updateHidden') === u.latest) return;
  bar.innerHTML = `<div class="update-text"><b>Vesper ${esc(u.latest)} is out</b><small>You have ${esc(u.current)}. Your packs, worlds and settings stay.</small></div>
    <div class="row"><button class="btn primary sm" data-u="get">Update</button><button class="btn sm" data-u="new">What’s new</button><button class="btn sm" data-u="hide" aria-label="Hide until the next version">Later</button></div>`;
  bar.hidden = false;
  bar.onclick = (e) => {
    const act = e.target.closest('[data-u]')?.dataset.u;
    if (act === 'get') updateSheet();
    else if (act === 'new') openUrl(u.page);
    else if (act === 'hide') { store.set('updateHidden', u.latest); bar.hidden = true; }
  };
}
checkUpdate();

// ---------- mock (plain browser only) ----------
async function mockInvoke(cmd, args) {
  await new Promise((r) => setTimeout(r, 250));
  const icon = 'logo.svg';
  if (cmd === 'cf_search') {
    const hits = Array.from({ length: 8 }, (_, i) => ({
      id: 100 + i + (args.index || 0), name: ['Prizma Visuals', 'Solar Shaders', 'Better Furniture Add-on', 'Newb X Legacy iOS', 'Skyblock Map', 'Faithful 32x'][i % 6], summary: 'A sample project used only when Vesper runs in a plain browser.',
      author: 'someone', downloads: 123456 * (i + 1), icon, url: 'https://www.curseforge.com/minecraft-bedrock', classId: [6929, 6929, 4984, 6929, 6913, 6929][i % 6],
      categories: ['Vibrant Visuals'], updated: new Date(Date.now() - i * 864e6).toISOString(), allowed: i !== 4, latest: { id: 1, fileName: 'pack.mcpack', url: 'https://example.com/pack.mcpack', size: 4.2e6 },
    }));
    return { hits, total: 240, index: args.index };
  }
  if (cmd === 'cf_project') return { ...(await mockInvoke('cf_search', { index: 0 })).hits[0], screenshots: [], files: [{ id: 1, fileName: 'PrizmaVisuals 1.3.10.mcpack', url: 'x', size: 5e6, date: new Date().toISOString(), versions: ['1.21.120'] }] };
  if (cmd === 'hzmods_search' && args.group === 'vesper') {
    const own = [["vesper_auto_sprint", "Auto Sprint", "Sprints whenever you walk forward, so you don't have to push the stick to its edge. Stops while you sneak; hunger rules still apply."], ["vesper_battery_saver", "Battery Saver", "Holds the frame rate down in menus (30 FPS) and to 5 FPS in the background, so the phone stays cool and the battery lasts. Optionally caps play at 30 FPS too."], ["vesper_camera", "Camera", "Set how far the third-person camera sits behind you, and skip the front-facing view when you switch views."], ["vesper_coords", "Coordinates", "Shows where you are (X Y Z) and which way you face in the top left corner, without the debug screen a phone has no key for."], ["vesper_death_point", "Death Point", "When you respawn, tells you in chat where you died (X Y Z and the dimension), so you can find your things."], ["vesper_effect_timers", "Effect Timers", "Lists your potion effects with their level and the time left, so you know when a potion is about to run out."], ["vesper_hotbar_refill", "Hotbar Refill", "When the stack in your hand runs out (blocks placed, food eaten, a tool broken), refills that slot from your inventory with the same item. No inventory juggling on a small screen."], ["vesper_keep_inventory", "Keep Inventory", "Turns on the Keep Inventory game rule in every world you open: dying keeps your items and experience. Touch controls make the odd fall more likely."], ["vesper_low_health", "Low Health Warning", "Glows the screen's edges red, pulsing, when you're down to three hearts: hard to miss on a small screen, where the hearts are tiny."], ["vesper_magnet", "Item Magnet", "Pulls dropped items and experience within a few blocks to you, so you don't have to walk over every one. Leaves what you throw yourself."], ["vesper_minimap", "Minimap", "A small map of the land around you in a corner of the screen, drawn by Horizon's own minimap. Pick its size, range, shape and corner."], ["vesper_perf_hud", "Performance", "Shows your frame rate in the top left corner, in green, yellow or red, and the slowest frame of the last second, so you can tell which settings help."], ["vesper_step_up", "Step Up", "Walks you up one-block steps without jumping, as on stairs: smoother than auto-jump on a touch stick."], ["vesper_tap_harvest", "Tap to Harvest", "Tap a fully grown crop to harvest it and plant it again. No breaking, no replanting by hand. Sneak to use an item on it instead."], ["vesper_zoom", "Zoom", "Pinch the game with two fingers to zoom in, like a spyglass you always carry. On a keyboard, hold C, and scroll to zoom further."]];
    const hits = own.filter(([, n, s]) => !args.query || (n + ' ' + s).toLowerCase().includes(args.query.toLowerCase()))
      .map(([id, name, summary], i) => ({ id, kind: 'native-mod', name, summary, authors: ['Vesper'], icon: '', version: '1.0.0', support: 'built-in', vesper: true,
        installed: i < 2, update: false, ...(i < 2 ? { on: i === 0 } : {}) }));
    return { hits, total: hits.length, categories: [] };
  }
  if (cmd === 'hzmods_search') {
    const kinds = args.group === 'shaders' ? ['shaderpack'] : args.group === 'native' ? ['native-mod'] : ['mod'];
    const hits = Array.from({ length: 6 }, (_, i) => ({
      id: 'sample' + i, kind: kinds[i % kinds.length], name: ['Copper Golems+', 'Better Lanterns', 'Alvorada', 'Cozy Biomes', 'Quick Stack', 'Night Skies'][i],
      summary: 'A sample project shown only when Vesper runs in a plain browser.', authors: ['someone'], icon: '', downloads: 1200 * (i + 1),
      updated: '2026-12-01', version: '1.' + i + '.0', size: 120000 * (i + 1), support: kinds[0] === 'native-mod' ? (i % 2 ? 'built-in' : 'native') : 'ok',
      installed: i === 1, update: false, ...(i === 1 ? { on: true } : {}),
    }));
    return { hits, total: hits.length, categories: [] };
  }
  // Java Edition in a plain browser: add ?java to the address
  if (cmd === 'horizon_status' && location.search.includes('java')) return { available: true, ready: !mockInvoke.noRes, folder: '', running: false };
  if (cmd === 'horizon_versions') return { resources: mockInvoke.noRes ? null : { version: '26.4.1', size: 1.52e9 }, packed: false, build: mockInvoke.noBuild ? 0 : 9.1e7 };
  if (cmd === 'horizon_delete_resources') { mockInvoke.noRes = true; return mockInvoke('horizon_status'); }
  if (cmd === 'build_delete_files') { mockInvoke.noBuild = true; return {}; }
  if (cmd === 'controls_edit') { toast('The touch controls editor opens here in the app.'); return {}; }
  if (cmd === 'controls_size') { if (args?.size) mockInvoke.cs = args.size; return { size: mockInvoke.cs || 1 }; }
  if (cmd.startsWith('profiles_')) {
    const st = (mockInvoke.pf ||= { current: 'default', profiles: [{ id: 'default', name: 'Default', worlds: 3, mods: 2 }, { id: 'a1b2c3d4', name: 'Skyblock', worlds: 1, mods: 0 }] });
    if (cmd === 'profiles_create') { const id = Math.random().toString(16).slice(2, 10); st.profiles.push({ id, name: args.name, worlds: 0, mods: 0 }); st.current = id; }
    if (cmd === 'profiles_select') st.current = args.id;
    if (cmd === 'profiles_rename') st.profiles.find((p) => p.id === args.id).name = args.name;
    if (cmd === 'profiles_remove' && args.id === 'default') Object.assign(st.profiles[0], { worlds: 0, mods: 0 });
    else if (cmd === 'profiles_remove') { st.profiles = st.profiles.filter((p) => p.id !== args.id); if (st.current === args.id) st.current = 'default'; }
    return JSON.parse(JSON.stringify(st));
  }
  if (cmd === 'hzmods_import') { mockInvoke.own = true; return { added: [{ title: 'Faithful 32x', kind: 'resourcepack' }], errors: [] }; }
  if (cmd === 'hzmods_installed') return [...(mockInvoke.own ? [{ id: 'file:resourcepacks/Faithful 32x.zip', title: 'Faithful 32x', version: '', kind: 'resourcepack', icon: '', summary: 'Added by you.' }] : []), { id: 'sample1', title: 'Better Lanterns', version: '1.1.0', kind: 'mod', icon: '', on: true, update: true, summary: 'A sample project.' }];
  if (cmd === 'hzmods_project') return { id: args.id, name: 'Better Lanterns', kind: 'mod', authors: ['someone'], version: '1.1.0', size: 240000, license: 'MIT', signed: true, description: 'A sample description.\nLine two.', support: 'ok', installed: false, page: 'https://playhorizon.dev/mods/sample', source: '' };
  if (cmd === 'hzmods_install') return { on: true, installed: true };
  if (cmd === 'hzmods_toggle') return { on: false };
  if (cmd === 'library') return [
    { file: 'PrizmaVisuals.mcpack', size: 5.1e6, ext: 'mcpack', kind: 'Resource pack', title: 'Prizma Visuals', description: 'Vibrant Visuals PBR pack', version: '1.3.10', min_engine: '1.21.120', packs: [], vibrant: true, shader_bin: false, scripts: false, icon, warnings: ['Vibrant Visuals pack: needs Minecraft 1.21.120+ and an A12 chip or newer, with Vibrant Visuals turned on in Video settings.'] },
    { file: 'Newb X.mcpack', size: 2.1e6, ext: 'mcpack', kind: 'Resource pack', title: 'Newb X Legacy', description: '', version: '15.50', min_engine: '', packs: [], vibrant: false, shader_bin: true, scripts: false, icon: null, warnings: ['Contains RenderDragon shader files (material.bin). Minecraft on stock iOS ignores them: they only work with a jailbreak or a patched game.'] },
    { file: 'Furniture.mcaddon', size: 9.4e6, ext: 'mcaddon', kind: 'Add-on', title: 'Better Furniture', description: 'Chairs and tables', version: '2.0.0', min_engine: '1.21.0', packs: [{ name: 'Furniture RP', kind: 'Resource pack', version: '2.0.0' }, { name: 'Furniture BP', kind: 'Behaviour pack', version: '2.0.0' }], vibrant: false, shader_bin: false, scripts: true, icon: null, warnings: [] },
  ];
  if (cmd === 'download' || cmd === 'import_file') return (await mockInvoke('library'))[0];
  if (cmd === 'native_bar') return { native: false };
  if (cmd === 'app_info') return { version: '0.1.0 (browser preview)' };
  if (cmd === 'app_update') return { current: '1.1.7', latest: '1.1.8', newer: true, tools: ['altstore', 'feather'], size: 137118139, sha256: 'x', ipa: 'https://github.com/Vesper-CO/vesper/releases/download/v1.1.8/Vesper-1.1.8.ipa', page: 'https://github.com/Vesper-CO/vesper/releases' };
  if (cmd === 'update_with') return {};
  if (cmd === 'update_file') return { completed: true };
  return {};
}
