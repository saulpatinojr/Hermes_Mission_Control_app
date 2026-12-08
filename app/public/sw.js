const BASE = new URL('./', self.location.href);
const CACHE = 'hermes-mission-control-shell-v2';

self.addEventListener('install', (event) => {
  event.waitUntil((async () => {
    const cache = await caches.open(CACHE);
    await cache.addAll([
      BASE.href,
      new URL('manifest.webmanifest', BASE).href,
      new URL('icon.svg', BASE).href,
      new URL('icon-192.png', BASE).href,
      new URL('icon-512.png', BASE).href,
      new URL('apple-touch-icon.png', BASE).href,
    ]);
    await self.skipWaiting();
  })());
});

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    const keys = await caches.keys();
    await Promise.all(keys.filter((key) => key.startsWith('hermes-mission-control-') && key !== CACHE).map((key) => caches.delete(key)));
    await self.clients.claim();
  })());
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== self.location.origin || !url.pathname.startsWith(BASE.pathname)) return;
  event.respondWith((async () => {
    const cache = await caches.open(CACHE);
    try {
      const response = await fetch(request);
      if (response.ok) await cache.put(request, response.clone());
      return response;
    } catch {
      const cached = await cache.match(request);
      if (cached) return cached;
      if (request.mode === 'navigate') return (await cache.match(BASE.href)) ?? Response.error();
      return Response.error();
    }
  })());
});
