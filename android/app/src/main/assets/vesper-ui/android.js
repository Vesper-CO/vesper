// Vesper for Android: the page talks to its native side (Launcher.java) the way it does on iOS. bridge.js posts
// to window.webkit.messageHandlers.vesper; here that is the WebView's VesperAndroid interface.
'use strict';
(() => {
  if (!window.VesperAndroid) return; // plain browser: app.js falls back to its mock data
  window.webkit = { messageHandlers: { vesper: { postMessage: (m) => window.VesperAndroid.post(JSON.stringify(m)) } } };
  window.__VESPER_ANDROID__ = true;
  document.documentElement.classList.add('android');
})();
