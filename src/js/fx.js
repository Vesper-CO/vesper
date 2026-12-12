// Small motion helpers: text swaps, number pop-in, confetti, particles, shake, success check,
// line reveals, input dissolve, morphing menus and the gooey add menu. Everything respects
// "reduce motion" and is decoration only: if an effect fails, the action it decorates still works.
const reduced = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const EASE = 'cubic-bezier(.22,1,.36,1)';

/** Swap an element's text with a soft blur cross-fade. */
export function swapText(el, text) {
  if (!el || (el.dataset.swap ?? el.textContent) === text) return;
  el.dataset.swap = text; // compare with the text we are heading to, not the one still fading out
  if (reduced() || !el.animate) { el.textContent = text; return; }
  el.getAnimations().forEach((a) => a.cancel());
  el.animate([{ opacity: 1, filter: 'blur(0)', transform: 'none' }, { opacity: 0, filter: 'blur(6px)', transform: 'translateY(-3px)' }], { duration: 140, easing: 'ease-in' })
    .onfinish = () => {
      el.textContent = text;
      el.animate([{ opacity: 0, filter: 'blur(6px)', transform: 'translateY(3px)' }, { opacity: 1, filter: 'blur(0)', transform: 'none' }], { duration: 260, easing: EASE });
    };
}

/** Show a number (or any short label) so that only the characters that changed pop in, one after another. */
export function popNumber(el, text) {
  if (!el) return;
  text = String(text);
  const old = el.dataset.v ?? '';
  if (old === text) return;
  el.dataset.v = text;
  if (reduced()) { el.textContent = text; return; }
  el.classList.add('digits');
  el.innerHTML = [...text].map((c, i) => `<span${c !== old[i] ? ` class="pop" style="animation-delay:${i * 35}ms"` : ''}>${c === ' ' ? '&nbsp;' : c.replace(/[<>&]/g, '')}</span>`).join('');
}

const layer = () => {
  let l = document.getElementById('fx-layer');
  if (!l) { l = document.createElement('div'); l.id = 'fx-layer'; document.body.append(l); }
  return l;
};
const center = (el) => { const r = el.getBoundingClientRect(); return { x: r.left + r.width / 2, y: r.top + r.height / 2, r }; };

/** Confetti that bursts up from a button and lands back around it. */
export function confetti(el, n = 34) {
  if (!el || reduced()) return;
  const { x, y, r } = center(el), L = layer();
  const cs = getComputedStyle(document.documentElement);
  const colors = [cs.getPropertyValue('--accent'), cs.getPropertyValue('--accent2'), '#ffd166', '#66e0a8', '#ff7aa2', '#7cc6ff'].map((c) => c.trim()).filter(Boolean);
  for (let i = 0; i < n; i++) {
    const p = document.createElement('i');
    p.className = 'confetti';
    p.style.cssText = `left:${x}px;top:${y}px;background:${colors[i % colors.length]};${i % 3 ? '' : 'border-radius:50%;'}`;
    L.append(p);
    const dx = (Math.random() - 0.5) * (r.width + 220), up = 90 + Math.random() * 130, land = r.height / 2 + 8 + Math.random() * 26, spin = (Math.random() - 0.5) * 900;
    p.animate([
      { transform: 'translate(-50%,-50%) rotate(0) scale(.6)', opacity: 1 },
      { transform: `translate(calc(-50% + ${dx * 0.6}px), calc(-50% - ${up}px)) rotate(${spin * 0.5}deg) scale(1)`, opacity: 1, offset: 0.35 },
      { transform: `translate(calc(-50% + ${dx}px), calc(-50% + ${land}px)) rotate(${spin}deg) scale(.9)`, opacity: 1, offset: 0.85 },
      { transform: `translate(calc(-50% + ${dx}px), calc(-50% + ${land}px)) rotate(${spin}deg) scale(.9)`, opacity: 0 },
    ], { duration: 1300 + Math.random() * 400, easing: 'cubic-bezier(.2,.7,.3,1)' }).onfinish = () => p.remove();
  }
}

/** Small particles scattering out of an element (the like/favourite button). */
export function particles(el, color, n = 12) {
  if (!el || reduced()) return;
  const { x, y } = center(el), L = layer();
  for (let i = 0; i < n; i++) {
    const p = document.createElement('i');
    p.className = 'spark';
    p.style.cssText = `left:${x}px;top:${y}px;background:${color}`;
    L.append(p);
    const a = (i / n) * Math.PI * 2 + Math.random() * 0.4, d = 18 + Math.random() * 22, s = 0.5 + Math.random() * 0.7;
    p.animate([
      { transform: 'translate(-50%,-50%) scale(0)', opacity: 1 },
      { transform: `translate(calc(-50% + ${Math.cos(a) * d}px), calc(-50% + ${Math.sin(a) * d}px)) scale(${s})`, opacity: 1, offset: 0.6 },
      { transform: `translate(calc(-50% + ${Math.cos(a) * d * 1.3}px), calc(-50% + ${Math.sin(a) * d * 1.3}px)) scale(0)`, opacity: 0 },
    ], { duration: 650, easing: 'cubic-bezier(.2,.8,.3,1)' }).onfinish = () => p.remove();
  }
}

/** An error shake where every swing is smaller than the one before. */
export function shake(el) {
  if (!el || reduced() || !el.animate) return;
  el.animate([0, -9, 8, -6, 4, -2, 0].map((x) => ({ transform: `translateX(${x}px)` })), { duration: 480, easing: 'ease-out' });
}

/** A check mark that comes into focus out of a heavy blur over an element, then leaves. */
export function successCheck(el) {
  if (!el || reduced()) return;
  const { x, y } = center(el), d = document.createElement('div');
  d.className = 'success-check';
  d.style.cssText = `left:${x}px;top:${y}px`;
  d.innerHTML = '<svg viewBox="0 0 52 52"><circle cx="26" cy="26" r="24"/><path d="M15 27l7 7 15-16"/></svg>';
  layer().append(d);
  d.animate([
    { opacity: 0, filter: 'blur(18px)', transform: 'translate(-50%,-50%) scale(.6)' },
    { opacity: 1, filter: 'blur(0)', transform: 'translate(-50%,-50%) scale(1)', offset: 0.3 },
    { opacity: 1, filter: 'blur(0)', transform: 'translate(-50%,-50%) scale(1)', offset: 0.75 },
    { opacity: 0, filter: 'blur(8px)', transform: 'translate(-50%,-50%) scale(1.08)' },
  ], { duration: 1500, easing: EASE }).onfinish = () => d.remove();
}

/** Reveal lines of text one after another: each later line trails the one before. */
export function revealLines(els, start = 0) {
  if (reduced()) return;
  [...els].filter(Boolean).forEach((el, i) => el.animate?.([
    { opacity: 0, filter: 'blur(8px)', transform: 'translateY(10px)', clipPath: 'inset(0 100% 0 0)' },
    { opacity: 1, filter: 'blur(0)', transform: 'none', clipPath: 'inset(0 0 0 0)' },
  ], { duration: 700, delay: start + i * 140, easing: EASE, fill: 'backwards' }));
}

/** Give a search field a clear button whose words dissolve away one by one. */
export function clearable(input) {
  if (!input || input.parentElement.classList.contains('clear-wrap')) return;
  const wrap = document.createElement('span');
  wrap.className = 'clear-wrap';
  input.replaceWith(wrap);
  wrap.append(input);
  const x = document.createElement('button');
  x.type = 'button'; x.className = 'clear-x'; x.setAttribute('aria-label', 'Clear search');
  x.innerHTML = '<svg viewBox="0 0 24 24"><path d="M7 7l10 10M17 7L7 17"/></svg>';
  wrap.append(x);
  const sync = () => wrap.classList.toggle('has', !!input.value);
  input.addEventListener('input', sync); sync();
  x.onclick = () => {
    const words = input.value.split(/(\s+)/);
    const fire = () => { input.value = ''; sync(); input.dispatchEvent(new Event('input', { bubbles: true })); input.focus(); };
    if (reduced() || !input.value) return fire();
    const cs = getComputedStyle(input), ghost = document.createElement('span');
    ghost.className = 'dissolve';
    ghost.style.cssText = `padding-left:${cs.paddingLeft};font:${cs.font}`;
    ghost.innerHTML = words.map((w) => (w.trim() ? `<span>${w.replace(/[<>&]/g, '')}</span>` : w.replace(/ /g, '&nbsp;'))).join('');
    wrap.append(ghost);
    input.style.color = 'transparent';
    const spans = [...ghost.querySelectorAll('span')];
    spans.forEach((s, i) => s.animate([
      { opacity: 1, filter: 'blur(0)', transform: 'none', textShadow: '0 0 0 transparent' },
      { opacity: 0, filter: 'blur(6px)', transform: 'translateY(-6px) scale(.96)', textShadow: '0 6px 10px rgba(0,0,0,.45)' },
    ], { duration: 380, delay: i * 55, easing: 'ease-in', fill: 'forwards' }));
    setTimeout(() => { ghost.remove(); input.style.color = ''; fire(); }, 380 + spans.length * 55);
  };
}

/** A menu that grows out of the button that opened it. items: [{value, html}] */
export function morphMenu(btn, items, onPick) {
  if (performance.now() - (btn._closedAt || 0) < 350) return; // this click is the one that just closed it
  document.querySelector('.morph-menu')?.remove();
  const r = btn.getBoundingClientRect(), m = document.createElement('div');
  m.className = 'morph-menu';
  m.setAttribute('role', 'listbox');
  m.style.cssText = `left:${r.left}px;top:${r.top}px;min-width:${r.width}px`;
  m.innerHTML = items.map((it) => `<button role="option" data-v="${it.value}" class="${it.active ? 'active' : ''}">${it.html}</button>`).join('');
  layer().append(m);
  // Open downwards if it fits, otherwise upwards; keep it inside the window.
  const h = m.offsetHeight, below = innerHeight - r.top - 12;
  if (h > below) m.style.top = Math.max(12, r.bottom - h) + 'px';
  const mr = m.getBoundingClientRect();
  const from = `inset(${r.top - mr.top}px ${mr.right - r.right}px ${mr.bottom - r.bottom}px ${r.left - mr.left}px round 16px)`;
  if (!reduced()) {
    m.animate([{ clipPath: from, opacity: 0.6 }, { clipPath: 'inset(0 0 0 0 round 16px)', opacity: 1 }], { duration: 380, easing: EASE });
    [...m.children].forEach((c, i) => c.animate([{ opacity: 0, transform: 'translateY(-4px)', filter: 'blur(4px)' }, { opacity: 1, transform: 'none', filter: 'blur(0)' }], { duration: 300, delay: 60 + i * 30, easing: EASE, fill: 'backwards' }));
  }
  btn.setAttribute('aria-expanded', 'true');
  const close = (pick) => {
    document.removeEventListener('pointerdown', outside, true); document.removeEventListener('keydown', key);
    btn.setAttribute('aria-expanded', 'false'); btn._closedAt = performance.now();
    if (reduced()) m.remove();
    else m.animate([{ clipPath: 'inset(0 0 0 0 round 16px)', opacity: 1 }, { clipPath: from, opacity: 0 }], { duration: 200, easing: 'ease-in' }).onfinish = () => m.remove();
    if (pick != null) onPick(pick);
  };
  const outside = (e) => { if (!m.contains(e.target)) close(); };
  const key = (e) => { if (e.key === 'Escape') close(); };
  setTimeout(() => { document.addEventListener('pointerdown', outside, true); document.addEventListener('keydown', key); });
  m.onclick = (e) => { const b = e.target.closest('[data-v]'); if (b) close(b.dataset.v); };
  m.querySelector('.active, button')?.focus({ preventScroll: true });
}

/** The gooey "+" menu: options squeeze out of the button like liquid. items: [{id, label, icon}] */
export function gooMenu(items, onPick) {
  ensureGooFilter();
  const n = items.length;
  const blobs = items.map((_, i) => `<i style="--i:${i + 1}"></i>`).join('');
  const btns = items.map((it, i) => `<button type="button" class="goo-opt" style="--i:${i + 1}" data-g="${it.id}" aria-label="${it.label}" data-tip="${it.label}">${it.icon}</button>`).join('');
  const wrap = document.createElement('div');
  wrap.className = 'goo-menu';
  wrap.style.setProperty('--n', n);
  wrap.innerHTML = `<div class="goo-bg" aria-hidden="true"><i></i>${blobs}</div><div class="goo-fg">${btns}<button type="button" class="goo-main" aria-label="Add" aria-expanded="false"><svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg></button></div>`;
  const main = wrap.querySelector('.goo-main');
  const set = (open) => { wrap.classList.toggle('open', open); main.setAttribute('aria-expanded', open); };
  main.onclick = () => set(!wrap.classList.contains('open'));
  wrap.addEventListener('click', (e) => { const b = e.target.closest('[data-g]'); if (b) { set(false); onPick(b.dataset.g); } });
  const away = (e) => { if (!wrap.isConnected) return document.removeEventListener('pointerdown', away); if (!wrap.contains(e.target)) set(false); };
  document.addEventListener('pointerdown', away);
  return wrap;
}
function ensureGooFilter() {
  if (document.getElementById('goo')) return;
  document.body.insertAdjacentHTML('beforeend', `<svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs><filter id="goo"><feGaussianBlur in="SourceGraphic" stdDeviation="7" result="b"/><feColorMatrix in="b" mode="matrix" values="1 0 0 0 0  0 1 0 0 0  0 0 1 0 0  0 0 0 22 -9" result="g"/><feComposite in="SourceGraphic" in2="g" operator="atop"/></filter></defs></svg>`);
}

/** Swap an icon button's contents with a quick rotate and blur. */
export function swapIcon(el, html) {
  if (!el) return;
  if (reduced() || !el.animate) { el.innerHTML = html; return; }
  el.animate([{ transform: 'none', filter: 'blur(0)', opacity: 1 }, { transform: 'rotate(-60deg) scale(.5)', filter: 'blur(4px)', opacity: 0 }], { duration: 130, easing: 'ease-in' })
    .onfinish = () => { el.innerHTML = html; el.animate([{ transform: 'rotate(60deg) scale(.5)', filter: 'blur(4px)', opacity: 0 }, { transform: 'none', filter: 'blur(0)', opacity: 1 }], { duration: 300, easing: 'cubic-bezier(.34,1.56,.64,1)' }); };
}

/** "Learn more" style arrow whose stem opens up on hover. */
export const ARROW = '<svg class="arrow" viewBox="0 0 16 16" aria-hidden="true"><path class="stem" d="M2 8h11"/><path d="M8.5 3.5L13 8l-4.5 4.5"/></svg>';
/** A checkbox whose check draws itself. */
export const checkbox = (id, on, label) => `<button type="button" class="check ${on ? 'on' : ''}" id="${id}" role="checkbox" aria-checked="${!!on}"><span class="box"><svg viewBox="0 0 16 16"><path d="M3.5 8.5l3 3 6-7"/></svg></span><span>${label}</span></button>`;
