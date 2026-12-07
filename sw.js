// Service worker do painel: abre rápido e funciona mesmo com internet ruim.
// Páginas e config: tenta a rede primeiro (sempre a versão nova) e usa a cópia guardada se cair.
// Imagens, fontes e a biblioteca: usa a cópia guardada. Dados da agenda (Supabase) nunca passam por aqui.
const VERSAO = 'agenda-v2';
const BASICO = ['./admin.html', './config.js', './admin.webmanifest', './assets/icons/icon-192.png', './assets/icons/icon-512.png',
  'https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2.45.4/dist/umd/supabase.min.js'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(VERSAO).then(c => c.addAll(BASICO)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== VERSAO).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
self.addEventListener('fetch', e => {
  const req = e.request, url = new URL(req.url);
  if (req.method !== 'GET' || url.hostname.endsWith('supabase.co')) return;
  const pagina = req.mode === 'navigate' || /\.(html|js|webmanifest)$/.test(url.pathname) && url.origin === location.origin;
  if (pagina) {
    e.respondWith(fetch(req).then(r => { const c = r.clone(); caches.open(VERSAO).then(k => k.put(req, c)); return r; })
      .catch(() => caches.match(req).then(r => r || caches.match('./admin.html'))));
  } else {
    e.respondWith(caches.match(req).then(r => r || fetch(req).then(res => {
      if (res.ok || res.type === 'opaque') { const c = res.clone(); caches.open(VERSAO).then(k => k.put(req, c)); }
      return res;
    })));
  }
});
