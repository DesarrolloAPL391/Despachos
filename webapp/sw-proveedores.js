// Service worker SOLO de la app de proveedores (sql/247).
//
// Va aparte del de la aplicación (sw.js), como el del preoperacional: el proveedor no tiene por qué
// descargar el ERP, y con scope 'proveedores.html' (más estrecho que el de sw.js) manda solo en esa
// página. Chrome exige manifiesto + service worker con manejador de fetch para ofrecer "Instalar".
const CACHE = 'prov-apl-v1';
const SHELL = [
  'proveedores.html',
  'js/config.js',
  'js/jsqr.min.js',
  'proveedores.webmanifest',
  'icons/icon-192.png', 'icons/icon-512.png', 'icons/logo.png',
];

self.addEventListener('install', (e) => {
  e.waitUntil(
    caches.open(CACHE)
      .then((c) => Promise.all(SHELL.map((u) => c.add(new Request(u, { cache: 'reload' })).catch(() => null))))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (e) => {
  e.waitUntil(
    caches.keys()
      .then((ks) => Promise.all(ks.filter((k) => k.startsWith('prov-apl-') && k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

// Los DATOS siempre van por red (Supabase es otro origen y no pasa por aquí): un ingreso guardado en
// caché sería un ingreso que nadie recibió. De caché sale solo la pantalla, y únicamente sin señal.
self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET') return;
  const url = new URL(req.url);
  if (url.origin !== self.location.origin) return;
  e.respondWith(
    fetch(req)
      .then((res) => {
        if (res && res.ok) { const copia = res.clone(); caches.open(CACHE).then((c) => c.put(req, copia)).catch(() => {}); }
        return res;
      })
      .catch(() => caches.match(req, { ignoreSearch: true }).then((hit) => hit || caches.match('proveedores.html')))
  );
});
