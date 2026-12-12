// Vesper in the merged iOS app: replaces Tauri's invoke/listen with a WKWebView bridge to the
// native side (Natives/vesper/VesperHomeViewController.m). CurseForge logic is ported from Vesper
// mobile's Rust (cf.rs); HTTP goes through native code, which adds the CurseForge key so it never
// reaches this page.
'use strict';
(() => {
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.vesper;
  if (!handler) return; // plain browser: app.js falls back to its mock data

  let seq = 0;
  const pending = new Map();
  const listeners = new Map();
  window.__vesperReply = (id, ok, value) => {
    const p = pending.get(id);
    if (!p) return;
    pending.delete(id);
    ok ? p.resolve(value) : p.reject(new Error(value || 'Failed'));
  };
  window.__vesperEmit = (event, payload) => {
    if (event === 'tab' && window.vesperNativeTab) window.vesperNativeTab(payload);
    for (const fn of listeners.get(event) || []) {
      try { fn({ payload }); } catch {}
    }
  };
  const native = (cmd, args = {}) => new Promise((resolve, reject) => {
    const id = ++seq;
    pending.set(id, { resolve, reject });
    handler.postMessage({ id, cmd, args });
  });

  // ---------- HTTP ----------
  const qs = (q) => Object.entries(q).filter(([, v]) => v !== undefined && v !== null && v !== '').map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`).join('&');
  const CF = 'https://api.curseforge.com/v1';
  const cfGet = (path, q = {}) => native('http_json', { url: `${CF}${path}${Object.keys(q).length ? '?' + qs(q) : ''}`, cf: true });

  // ---------- CurseForge (cf.rs) ----------
  const GAME_BEDROCK = 78022;
  const fileJson = (f) => ({ id: f.id, name: f.displayName, fileName: f.fileName, url: f.downloadUrl, size: f.fileLength, date: f.fileDate, versions: f.gameVersions, release: f.releaseType });
  function projectJson(m) {
    const files = [...(m.latestFiles || [])].sort((a, b) => String(b.fileDate || '').localeCompare(String(a.fileDate || '')));
    const latest = files.find((f) => typeof f.downloadUrl === 'string') || files[0];
    return {
      id: m.id, name: m.name, summary: m.summary, author: (m.authors || [])[0]?.name ?? null, downloads: m.downloadCount,
      icon: m.logo?.thumbnailUrl ?? null, url: m.links?.websiteUrl ?? null, classId: m.classId,
      categories: (m.categories || []).map((c) => c.name), updated: m.dateModified,
      allowed: m.allowModDistribution !== false, latest: latest ? fileJson(latest) : null,
    };
  }
  async function cfSearch({ classId, query, sort, index }) {
    const field = { featured: 1, updated: 3, name: 4, downloads: 6 }[sort] || 2;
    const v = await cfGet('/mods/search', {
      gameId: GAME_BEDROCK, sortField: field, sortOrder: field === 4 ? 'asc' : 'desc', pageSize: 30, index: index || 0,
      classId: classId || undefined, searchFilter: (query || '').trim() || undefined,
    });
    return { hits: (v.data || []).map(projectJson), total: v.pagination?.totalCount || 0, index };
  }
  async function cfProject({ id }) {
    const [m, f] = await Promise.all([cfGet(`/mods/${id}`), cfGet(`/mods/${id}/files`, { pageSize: 25 }).catch(() => null)]);
    const p = projectJson(m.data);
    p.screenshots = (m.data.screenshots || []).slice(0, 6).map((s) => s.thumbnailUrl);
    p.files = ((f && f.data) || []).map(fileJson);
    return p;
  }
  const local = {
    cf_search: cfSearch,
    cf_project: cfProject,
  };

  const invoke = (cmd, args) => (local[cmd] ? local[cmd](args || {}) : native(cmd, args || {}));
  const listen = async (event, fn) => {
    if (!listeners.has(event)) listeners.set(event, new Set());
    listeners.get(event).add(fn);
    return () => listeners.get(event).delete(fn);
  };
  window.__TAURI__ = { core: { invoke }, event: { listen } };
  window.__VESPER_APP__ = true;
})();
