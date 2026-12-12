// Vesper's micro-interactions (the 20 "high craft" transitions), used by app.js.
// Touch first: tilt and glare follow the finger, haptics come from the app (UIFeedbackGenerator through
// the bridge), and Reduce Motion (prefers-reduced-motion) turns every effect into a plain state change.
'use strict';
const FX = (() => {
  const mq = matchMedia('(prefers-reduced-motion: reduce)');
  const still = () => mq.matches;
  const wait = (ms) => new Promise((r) => setTimeout(r, ms));
  // An animation's end, or its planned length at the latest: a paused timeline (a page in the
  // background) must not hold up the state change behind it.
  const ended = (a, ms) => Promise.race([a.finished.catch(() => {}), wait(ms + 40)]);
  const escH = (s) => String(s ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  const haptic = (kind = 'light') => {
    if (window.__VESPER_APP__ && window.__TAURI__) window.__TAURI__.core.invoke('haptic', { kind }).catch(() => {});
  };

  const CHECK = '<svg viewBox="0 0 24 24" class="fx-checkmark"><path d="M5 12.5l4.5 4.5L19 7.5"/></svg>';
  const icons = {
    check: CHECK,
    chev: '<svg viewBox="0 0 24 24" class="fx-chev"><path d="m7 10 5 5 5-5"/></svg>',
    // 19: "learn more" arrow; the shaft grows and the head moves out when pressed
    arrow: '<svg viewBox="0 0 24 24" class="fx-arrow" aria-hidden="true"><path class="shaft" d="M5 12h10"/><path class="head" d="m11 7 5 5-5 5"/></svg>',
  };

  // iOS WebKit applies :active only when the page listens for touches.
  document.addEventListener('touchstart', () => {}, { passive: true });

  // The gooey filter (5), once.
  document.body.insertAdjacentHTML('beforeend', `<svg width="0" height="0" style="position:absolute" aria-hidden="true"><defs>
    <filter id="fx-goo"><feGaussianBlur in="SourceGraphic" stdDeviation="6" result="b"/>
    <feColorMatrix in="b" mode="matrix" values="1 0 0 0 0  0 1 0 0 0  0 0 1 0 0  0 0 0 22 -10" result="g"/>
    <feComposite in="SourceGraphic" in2="g" operator="atop"/></filter></defs></svg>`);

  // ---------- 1. 3D tilt with a glare under the finger ----------
  function tilt(root, selector) {
    root.addEventListener('pointerdown', (e) => {
      const card = e.target.closest(selector);
      if (!card || still() || e.target.closest('button, input, select, a')) return;
      const ac = new AbortController();
      const move = (ev) => {
        const r = card.getBoundingClientRect();
        const x = Math.min(1, Math.max(0, (ev.clientX - r.left) / r.width));
        const y = Math.min(1, Math.max(0, (ev.clientY - r.top) / r.height));
        card.style.setProperty('--rx', ((0.5 - y) * 8).toFixed(2) + 'deg');
        card.style.setProperty('--ry', ((x - 0.5) * 10).toFixed(2) + 'deg');
        card.style.setProperty('--gx', (x * 100).toFixed(1) + '%');
        card.style.setProperty('--gy', (y * 100).toFixed(1) + '%');
      };
      move(e);
      // A short delay, so a scroll (which cancels the pointer) never tilts anything.
      const t = setTimeout(() => card.classList.add('fx-tilting'), 70);
      const end = () => {
        clearTimeout(t);
        ac.abort();
        card.classList.remove('fx-tilting');
        card.style.removeProperty('--rx');
        card.style.removeProperty('--ry');
      };
      card.addEventListener('pointermove', move, { signal: ac.signal, passive: true });
      for (const type of ['pointerup', 'pointercancel', 'pointerleave']) card.addEventListener(type, end, { signal: ac.signal });
    }, { passive: true });
  }

  // ---------- 2. numbers pop in, one character after another ----------
  function digits(el, text) {
    text = String(text ?? '');
    if (!el || el.dataset.fxText === text) return;
    el.dataset.fxText = text;
    if (still() || !text) { el.textContent = text; return; }
    el.setAttribute('aria-label', text);
    el.innerHTML = [...text].map((c, i) => `<span class="fx-d" aria-hidden="true" style="--i:${i}">${c === ' ' ? '&nbsp;' : escH(c)}</span>`).join('');
  }

  // ---------- 3. text state swap: a soft blur cross-fade (6: icons swap inside it) ----------
  async function swap(el, html) {
    if (!el) return null;
    let cur = el.querySelector(':scope > .fx-l');
    if (!cur) { el.innerHTML = `<span class="fx-l">${el.innerHTML}</span>`; cur = el.firstElementChild; }
    if (still()) { cur.innerHTML = html; return cur; }
    const token = (el._fxSwap = (el._fxSwap || 0) + 1);
    const out = cur.animate([{ opacity: 1, filter: 'blur(0px)' }, { opacity: 0, filter: 'blur(6px)' }], { duration: 130, easing: 'ease-in', fill: 'forwards' });
    await ended(out, 130);
    if (token !== el._fxSwap) return cur;
    cur.innerHTML = html;
    out.cancel();
    cur.animate([{ opacity: 0, filter: 'blur(6px)', transform: 'translateY(3px)' }, { opacity: 1, filter: 'blur(0px)', transform: 'none' }], { duration: 260, easing: 'cubic-bezier(.2,.8,.2,1)' });
    return cur;
  }

  // ---------- particles on one canvas: 4 (confetti) and 18 (burst) ----------
  let cv, g, raf = 0;
  const systems = new Set();
  function fit() {
    const d = Math.min(window.devicePixelRatio || 1, 2);
    cv.width = innerWidth * d;
    cv.height = innerHeight * d;
    g.setTransform(d, 0, 0, d, 0, 0);
  }
  function run(parts, step, draw) {
    if (!cv) {
      cv = document.createElement('canvas');
      cv.className = 'fx-canvas';
      cv.setAttribute('aria-hidden', 'true');
      document.body.appendChild(cv);
      g = cv.getContext('2d');
      fit();
      addEventListener('resize', fit);
    }
    systems.add({ parts, step, draw });
    if (!raf) raf = requestAnimationFrame(tick);
  }
  function tick() {
    g.clearRect(0, 0, innerWidth, innerHeight);
    for (const s of systems) {
      s.parts = s.parts.filter(s.step);
      for (const p of s.parts) { g.save(); s.draw(p); g.restore(); }
      if (!s.parts.length) systems.delete(s);
    }
    raf = systems.size ? requestAnimationFrame(tick) : 0;
  }
  const COLORS = ['#b3a7ff', '#8f7cff', '#6f5cf2', '#ffffff', '#66e0a8', '#f2c35b'];

  // 4. Confetti that bursts up from a button and settles back onto its top edge.
  function confetti(target, count = 44) {
    if (!target || !target.isConnected) return;
    haptic('success');
    const r = target.getBoundingClientRect();
    if (still() || !r.width) return;
    const parts = Array.from({ length: count }, (_, i) => ({
      x: r.left + r.width / 2 + (Math.random() - 0.5) * r.width * 0.5, y: r.top + 2,
      vx: (Math.random() - 0.5) * 6.5, vy: -(5 + Math.random() * 6.5),
      w: 4 + Math.random() * 4, h: 6 + Math.random() * 5, rot: Math.random() * 6.28, vr: (Math.random() - 0.5) * 0.35,
      c: COLORS[i % COLORS.length], landed: false, life: 1,
    }));
    run(parts, (p) => {
      if (!p.landed) {
        p.vy += 0.32; p.vx *= 0.985; p.x += p.vx; p.y += p.vy; p.rot += p.vr;
        if (p.vy > 0 && p.y >= r.top - 2 && p.y < r.top + 14 && p.x > r.left + 4 && p.x < r.right - 4) {
          p.landed = true; p.y = r.top - 1.5; p.rot = Math.round(p.rot / Math.PI) * Math.PI + (Math.random() - 0.5) * 0.5;
        }
        if (p.y > innerHeight + 30) p.life = 0;
      } else {
        p.life -= 0.014;
      }
      return p.life > 0;
    }, (p) => {
      g.globalAlpha = Math.max(0, Math.min(1, p.life * 1.4));
      g.translate(p.x, p.y);
      g.rotate(p.rot);
      g.fillStyle = p.c;
      g.fillRect(-p.w / 2, -p.h / 2, p.w, p.h);
    });
  }

  // 18. A burst of small particles scattering from a button (the "like" burst).
  function burst(target, count = 18) {
    if (!target || !target.isConnected) return;
    const r = target.getBoundingClientRect();
    if (still() || !r.width) return;
    const cx = r.left + r.width / 2, cy = r.top + r.height / 2;
    const parts = Array.from({ length: count }, (_, i) => {
      const a = (i / count) * Math.PI * 2 + Math.random() * 0.5;
      const v = 2.6 + Math.random() * 3.2;
      return { x: cx, y: cy, vx: Math.cos(a) * v, vy: Math.sin(a) * v, s: 2 + Math.random() * 2.6, star: i % 3 === 0, c: COLORS[i % 4], life: 1 };
    });
    run(parts, (p) => {
      p.vx *= 0.9; p.vy *= 0.9; p.x += p.vx; p.y += p.vy; p.life -= 0.028;
      return p.life > 0;
    }, (p) => {
      g.globalAlpha = Math.max(0, p.life);
      g.fillStyle = p.c;
      g.translate(p.x, p.y);
      const s = p.s * (0.6 + p.life * 0.6);
      if (p.star) {
        g.beginPath();
        for (let k = 0; k < 8; k++) {
          const rr = k % 2 ? s * 0.35 : s * 1.6;
          g.lineTo(Math.cos((k * Math.PI) / 4) * rr, Math.sin((k * Math.PI) / 4) * rr);
        }
        g.closePath();
        g.fill();
      } else {
        g.beginPath();
        g.arc(0, 0, s, 0, 6.283);
        g.fill();
      }
    });
  }

  // ---------- 5. gooey "+" menu: the options stretch out of the button like liquid ----------
  function closePlus(now = false) {
    const w = document.querySelector('.fx-plus');
    if (!w || w.classList.contains('closing')) return;
    w.classList.add('closing');
    setTimeout(() => w.remove(), now || still() ? 0 : 200);
  }
  function plusMenu(btn, options) {
    if (document.querySelector('.fx-plus')) return closePlus();
    haptic('medium');
    const r = btn.getBoundingClientRect();
    const h = 42;
    const right = innerWidth - r.right;
    const tops = options.map((_, i) => r.bottom + 12 + i * (h + 10));
    const wrap = document.createElement('div');
    wrap.className = 'fx-plus';
    wrap.innerHTML = `
      <div class="fx-goo">
        <i class="fx-blob anchor" style="left:${r.left}px;top:${r.top}px;width:${r.width}px;height:${r.height}px"></i>
        ${tops.map((t, i) => `<i class="fx-blob opt" style="--i:${i};right:${right}px;top:${t}px;height:${h}px;--from:${r.top + r.height / 2 - (t + h / 2)}px"></i>`).join('')}
      </div>
      ${options.map((o, i) => `<button class="fx-plus-opt" style="--i:${i};right:${right}px;top:${tops[i]}px;height:${h}px" data-i="${i}">${o.icon || ''}<span>${escH(o.label)}</span></button>`).join('')}
      <button class="fx-plus-x" aria-label="Close" style="left:${r.left}px;top:${r.top}px;width:${r.width}px;height:${r.height}px">
        <svg viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></svg></button>`;
    document.body.appendChild(wrap);
    // Each liquid blob is as wide as its label.
    $$fx('.fx-plus-opt', wrap).forEach((b, i) => { wrap.querySelectorAll('.fx-blob.opt')[i].style.width = b.offsetWidth + 'px'; });
    wrap.addEventListener('click', (e) => {
      const o = e.target.closest('.fx-plus-opt');
      closePlus();
      if (o) options[+o.dataset.i].run();
    });
  }
  const $$fx = (s, el) => [...el.querySelectorAll(s)];

  // ---------- 8. group lift: the pressed one rises, its neighbours a little ----------
  function liftGroup(root, selector) {
    root.addEventListener('pointerdown', (e) => {
      const el = e.target.closest(selector);
      if (!el || still() || !el.parentElement) return;
      const sibs = [...el.parentElement.children].filter((c) => c.matches(selector));
      const i = sibs.indexOf(el);
      sibs.forEach((s, j) => {
        const d = Math.abs(j - i);
        if (d < 3) s.style.setProperty('--lift', [1, 0.45, 0.15][d]);
      });
      const ac = new AbortController();
      const reset = () => { ac.abort(); sibs.forEach((s) => s.style.removeProperty('--lift')); };
      for (const t of ['pointerup', 'pointercancel']) document.addEventListener(t, reset, { signal: ac.signal });
    }, { passive: true });
  }

  // ---------- 10. error shake, each swing smaller than the last ----------
  function shake(el, delay = 0) {
    if (!el) return;
    haptic('error');
    if (still()) return;
    el.animate([0, -11, 9, -6.5, 4.5, -2.5, 1, 0].map((x) => ({ transform: `translateX(${x}px)` })), { duration: 480, delay, easing: 'ease-out' });
  }

  // ---------- 11. clearing a field: each word blurs away with its own shadow ----------
  async function dissolveClear(input) {
    const text = input.value;
    if (!text) return;
    if (still()) { input.value = ''; return; }
    const cs = getComputedStyle(input);
    const r = input.getBoundingClientRect();
    const ov = document.createElement('div');
    ov.className = 'fx-dissolve';
    Object.assign(ov.style, {
      left: r.left + 'px', top: r.top + 'px', width: r.width + 'px', height: r.height + 'px',
      paddingLeft: cs.paddingLeft, paddingRight: cs.paddingRight, font: cs.font, letterSpacing: cs.letterSpacing, color: cs.color,
    });
    let n = 0;
    ov.innerHTML = `<span style="transform:translateX(${-input.scrollLeft}px)">${text.split(/(\s+)/).map((w) => (/^\s*$/.test(w) ? w : `<span class="fx-word" style="--i:${n++}">${escH(w)}</span>`)).join('')}</span>`;
    document.body.appendChild(ov);
    input.classList.add('fx-hide-text');
    await wait(360 + Math.min(n, 12) * 45);
    input.value = '';
    input.classList.remove('fx-hide-text');
    ov.remove();
  }

  // ---------- 12. skeletons give way to content through a blur ----------
  function reveal(list, from = 0) {
    if (!list) return;
    [...list.children].forEach((c, i) => {
      if (i < from) return;
      c.classList.add('fx-reveal');
      c.style.setProperty('--i', Math.min(i - from, 8));
    });
  }

  // ---------- 16. a menu that grows out of its button ----------
  function menu(anchor, items, current) {
    return new Promise((resolve) => {
      document.querySelector('.fx-menu-wrap')?.remove();
      haptic('select');
      const r = anchor.getBoundingClientRect();
      const wrap = document.createElement('div');
      wrap.className = 'fx-menu-wrap';
      const m = document.createElement('div');
      m.className = 'fx-menu';
      m.setAttribute('role', 'menu');
      m.innerHTML = items.map(([v, l], i) => `<button role="menuitemradio" aria-checked="${String(v) === String(current)}" data-v="${escH(v)}" style="--i:${i}"><span>${escH(l)}</span>${String(v) === String(current) ? CHECK : ''}</button>`).join('');
      wrap.appendChild(m);
      document.body.appendChild(wrap);
      const mw = Math.max(r.width, m.offsetWidth);
      const mh = m.offsetHeight;
      m.style.width = mw + 'px';
      const below = r.top + mh < innerHeight - 100;
      // Grow leftwards from the button's right edge when that fits, else rightwards from its left
      // edge; always on screen. It opens out of the button, wherever the button sits inside it.
      const left = Math.min(Math.max(8, r.right - mw >= 8 ? r.right - mw : r.left), innerWidth - mw - 8);
      m.style.left = left + 'px';
      m.style.top = (below ? r.top : r.bottom - mh) + 'px';
      const l = Math.max(0, r.left - left), rr = Math.max(0, left + mw - r.right);
      const from = below
        ? `inset(0px ${rr}px ${mh - r.height}px ${l}px round 11px)`
        : `inset(${mh - r.height}px ${rr}px 0px ${l}px round 11px)`;
      if (!still()) {
        m.animate([{ clipPath: from, opacity: 0.7 }, { clipPath: 'inset(0px 0px 0px 0px round 16px)', opacity: 1 }], { duration: 420, easing: 'cubic-bezier(.34,1.25,.64,1)' });
      }
      let done = false;
      const close = async (v) => {
        if (done) return;
        done = true;
        if (v != null) haptic('select');
        resolve(v);
        if (!still()) {
          await ended(m.animate([{ clipPath: 'inset(0px 0px 0px 0px round 16px)', opacity: 1 }, { clipPath: from, opacity: 0 }], { duration: 170, easing: 'ease-in', fill: 'forwards' }), 170);
        }
        wrap.remove();
      };
      wrap.addEventListener('click', (e) => {
        const b = e.target.closest('[data-v]');
        close(b ? b.dataset.v : null);
      });
    });
  }

  // ---------- 19. "learn more" arrows stay open briefly after a tap ----------
  document.addEventListener('pointerdown', (e) => {
    const b = e.target.closest('.btn');
    if (!b || !b.querySelector('.fx-arrow')) return;
    b.classList.add('fx-pressed');
    clearTimeout(b._fxArrow);
    b._fxArrow = setTimeout(() => b.classList.remove('fx-pressed'), 450);
  }, { passive: true });
  function arrows(root = document) {
    root.querySelectorAll('[data-link]').forEach((b) => {
      if (!b.querySelector('.fx-arrow')) b.insertAdjacentHTML('beforeend', icons.arrow);
    });
  }

  // ---------- 20. checkboxes draw their check (CSS); a tick of haptics ----------
  document.addEventListener('change', (e) => {
    if (e.target.matches('.fx-cb input[type=checkbox]')) haptic('light');
  });

  // Success mark for toasts (7): it comes into focus out of a heavy blur.
  const okCheck = `<span class="fx-okcheck" aria-hidden="true">${CHECK}</span>`;

  return { still, wait, haptic, icons, okCheck, tilt, digits, swap, confetti, burst, plusMenu, closePlus, liftGroup, shake, dissolveClear, reveal, menu, arrows };
})();
