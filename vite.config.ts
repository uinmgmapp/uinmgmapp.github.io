import { defineConfig, type Plugin } from 'vite';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
const __dirname = fileURLToPath(new URL('.', import.meta.url));
import { createHash } from 'node:crypto';

// Writes field/sw.js after the build, with the exact list of files to keep on
// the phone so the field app opens without signal.
function fieldServiceWorker(): Plugin {
  return {
    name: 'field-service-worker',
    apply: 'build',
    generateBundle(_opts, bundle) {
      const files = Object.keys(bundle).filter((f) => !f.endsWith('.map') && !f.endsWith('.woff') && f !== 'field/sw.js');
      const precache = ['/field/', '/field/manifest.webmanifest', '/field/icon-192.png', ...files.map((f) => '/' + f)];
      const version = createHash('sha256').update(precache.join('|')).digest('hex').slice(0, 12);
      const code = `// Generated at build time. Do not edit.
const VERSION = 'field-${version}';
const PRECACHE = ${JSON.stringify(precache)};
self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(VERSION).then((c) => c.addAll(PRECACHE)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((keys) => Promise.all(keys.filter((k) => k.startsWith('field-') && k !== VERSION).map((k) => caches.delete(k))))
    .then(() => self.clients.claim()));
});
self.addEventListener('fetch', (e) => {
  const req = e.request;
  const url = new URL(req.url);
  if (req.method !== 'GET' || url.origin !== self.location.origin) return; // never cache the database
  if (req.mode === 'navigate') {
    e.respondWith(fetch(req).then((res) => {
      const copy = res.clone();
      caches.open(VERSION).then((c) => c.put('/field/', copy));
      return res;
    }).catch(() => caches.match('/field/')));
    return;
  }
  e.respondWith(caches.match(req).then((hit) => hit || fetch(req)));
});
// BCP alerts: show the notification even when the app is closed, and open the app at the answer screen when tapped
self.addEventListener('push', (e) => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (_) { d = { title: 'Emergency alert', body: e.data ? e.data.text() : '' }; }
  const url = typeof d.url === 'string' && d.url.startsWith('/field/') ? d.url : '/field/#bcp';
  e.waitUntil(self.registration.showNotification(d.title || 'Emergency alert', {
    body: d.body || '', tag: d.tag || 'bcp', renotify: true, requireInteraction: true,
    icon: '/field/icon-192.png', badge: '/field/icon-192.png', data: { url }, vibrate: [300, 150, 300, 150, 300],
  }));
});
self.addEventListener('notificationclick', (e) => {
  e.notification.close();
  const url = (e.notification.data && e.notification.data.url) || '/field/#bcp';
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
    for (const c of list) {
      if (c.url.includes('/field/')) { c.postMessage({ bcp: url }); return c.focus(); }
    }
    return self.clients.openWindow(url);
  }));
});
`;
      this.emitFile({ type: 'asset', fileName: 'field/sw.js', source: code });
    },
  };
}

export default defineConfig({
  root: resolve(__dirname, 'apps'),
  publicDir: resolve(__dirname, 'apps/public'),
  base: '/',
  build: {
    outDir: resolve(__dirname, 'dist'),
    emptyOutDir: true,
    sourcemap: false,
    // not 'assets': the Assets platform is served at /assets/ from its own repository
    assetsDir: 'static',
    rollupOptions: {
      input: {
        portal: resolve(__dirname, 'apps/index.html'),
        admin: resolve(__dirname, 'apps/admin/index.html'),
        field: resolve(__dirname, 'apps/field/index.html'),
      },
    },
  },
  plugins: [fieldServiceWorker()],
});
