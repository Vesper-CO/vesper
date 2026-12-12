import { invoke } from '../api.js';
import { S, activeAccount, byFav, isFav } from '../state.js';
import { esc, skeleton, LOADER_NAMES, ramLabel } from '../util.js';
import { go, play, syncPlayUI } from '../shell.js';
import { morphMenu, revealLines, swapText, ARROW } from '../fx.js';

const NEWS_URL = 'https://www.minecraft.net/en-us/updates';
const greeting = () => { const h = new Date().getHours(); return h < 5 ? 'Still up' : h < 12 ? 'Good morning' : h < 18 ? 'Good afternoon' : 'Good evening'; };
const CARET = '<svg class="caret" viewBox="0 0 24 24"><path d="M6 9l6 6 6-6"/></svg>';
const instLine = (i) => `${esc(LOADER_NAMES[i.loader])} ${esc(i.mc_version)}`;

export async function render(el) {
  const acct = activeAccount();
  if (!S.instances.some((i) => i.id === S.homeInstance)) S.homeInstance = byFav(S.instances)[0]?.id ?? null;
  const recent = S.instances.filter((i) => i.last_played).slice(0, 4);
  const cur = S.instances.find((i) => i.id === S.homeInstance);

  el.innerHTML = `<div class="page">
    <section class="hero">
      <div>
        <h1>${acct ? `${greeting()}, ${esc(acct.name)}` : 'Welcome to Vesper'}</h1>
        <p class="muted" style="margin-top:6px">${acct ? 'Pick an instance and jump in.' : 'Sign in with Microsoft to start playing.'}</p>
      </div>
      <div class="stack" id="stack" hidden title="Minecraft news"></div>
      <div class="play-box">
        ${S.instances.length
          ? `<button class="picker" id="home-inst" aria-haspopup="listbox" aria-expanded="false" aria-label="Instance"><span class="name">${esc(cur?.name)}</span><span class="chip accent" id="home-ver">${cur ? instLine(cur) : ''}</span>${CARET}</button>
             <button class="btn primary play" id="play" data-play="${S.homeInstance}"><svg viewBox="0 0 24 24"><path d="M7 4l13 8-13 8z"/></svg><span>Play</span></button>`
          : `<button class="btn primary play more" id="new"><span>Create your first instance</span>${ARROW}</button>`}
        <div class="stage" id="stage"></div>
      </div>
    </section>
    ${recent.length ? `<h2>Recent instances</h2><div class="grid">${recent.map((i) => `
      <button class="card" data-open="${i.id}" style="text-align:left">
        <h3>${esc(i.name)}</h3>
        <div class="chips"><span class="chip accent">${LOADER_NAMES[i.loader]}</span><span class="chip">${esc(i.mc_version)}</span>${i.loader === 'rust' ? '' : `<span class="chip">${ramLabel(i.ram_mb)}</span>`}</div>
      </button>`).join('')}</div>` : ''}
    <h2>Minecraft news</h2>
    <div class="news" id="news">${skeleton(3, 'news-card')}</div>
  </div>`;
  revealLines(el.querySelectorAll('.hero h1, .hero h1 + p'), 120);

  const pick = (id) => {
    S.homeInstance = id;
    const i = S.instances.find((x) => x.id === id);
    swapText(el.querySelector('#home-inst .name'), i.name);
    swapText(el.querySelector('#home-ver'), `${LOADER_NAMES[i.loader]} ${i.mc_version}`);
    el.querySelector('#play').dataset.play = id;
    syncPlayUI();
  };
  const picker = el.querySelector('#home-inst');
  if (picker) picker.onclick = () => morphMenu(picker, byFav(S.instances).map((i) => ({
    value: i.id, active: i.id === S.homeInstance,
    html: `<span class="grow"><b>${esc(i.name)}</b><br><small>${instLine(i)}</small></span>${isFav(i.id) ? '<span class="fav">&#9829;</span>' : ''}`,
  })), pick);
  el.querySelector('#play')?.addEventListener('click', () => play(S.homeInstance));
  el.querySelector('#new')?.addEventListener('click', () => go('instances'));
  el.querySelectorAll('[data-open]').forEach((b) => b.addEventListener('click', () => { pick(b.dataset.open); el.querySelector('.hero')?.scrollIntoView({ behavior: 'smooth' }); }));
  syncPlayUI();

  const box = el.querySelector('#news');
  invoke('get_news').then((items) => {
    if (!box.isConnected) return;
    box.innerHTML = items.length ? items.map((n) => `<button class="news-card" data-ext="${NEWS_URL}">
        ${n.image ? `<img loading="lazy" alt="" src="${esc(n.image)}">` : '<img alt="">'}
        <div><b>${esc(n.title)}</b><small class="muted">Java Edition ${esc(n.version)}</small><span class="read">Read more ${ARROW}</span></div></button>`).join('')
      : '<p class="muted">No news right now.</p>';
    box.querySelectorAll('[data-ext]').forEach((b) => b.addEventListener('click', () => invoke('open_url', { url: b.dataset.ext })));
    // the latest three news pictures, stacked in the hero; they fan out on hover
    const pics = items.filter((n) => n.image).slice(0, 3).reverse();
    const stack = el.querySelector('#stack');
    if (stack && pics.length === 3) {
      stack.innerHTML = pics.map((n) => `<img alt="" src="${esc(n.image)}">`).join('') + '<small>Latest news</small>';
      stack.hidden = false;
      stack.onclick = () => invoke('open_url', { url: NEWS_URL });
    }
  }).catch(() => (box.innerHTML = '<p class="muted">News could not be loaded. Check your connection.</p>'));
}
