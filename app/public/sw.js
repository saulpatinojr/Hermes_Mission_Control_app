const BASE = new URL('./', self.location.href);
const CACHE = 'hermes-mission-control-shell-v2';

self.addEventListener('install', (event) => {
  event.waitUntil(
    (async () => {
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
    })(),
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      const keys = await caches.keys();
      await Promise.all(
        keys
          .filter(
            (key) => key.startsWith('hermes-mission-control-') && key !== CACHE,
          )
          .map((key) => caches.delete(key)),
      );
      await self.clients.claim();
    })(),
  );
});

self.addEventListener('fetch', (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (
    request.method !== 'GET' ||
    url.origin !== self.location.origin ||
    !url.pathname.startsWith(BASE.pathname)
  )
    return;
  event.respondWith(
    (async () => {
      const cache = await caches.open(CACHE);
      try {
        const response = await fetch(request);
        if (response.ok) await cache.put(request, response.clone());
        return response;
      } catch {
        const cached = await cache.match(request);
        if (cached) return cached;
        if (request.mode === 'navigate')
          return (await cache.match(BASE.href)) ?? Response.error();
        return Response.error();
      }
    })(),
  );
});

self.addEventListener('push', (event) => {
  event.waitUntil(
    (async () => {
      let payload = {};
      try {
        const value = event.data?.json();
        if (value && typeof value === 'object' && !Array.isArray(value))
          payload = value;
      } catch {
        // Malformed or empty push data still produces the generic notification.
      }

      const title =
        typeof payload.title === 'string' && payload.title.trim()
          ? payload.title.trim()
          : 'Hermes Mission Control';
      const body =
        typeof payload.body === 'string' && payload.body.trim()
          ? payload.body.trim()
          : 'New activity on your board';
      const icon = new URL('icon-192.png', BASE).href;

      await self.registration.showNotification(title, {
        body,
        icon,
        badge: icon,
        data: {
          requestId:
            typeof payload.task_id === 'string'
              ? payload.task_id
              : typeof payload.requestId === 'string'
                ? payload.requestId
                : null,
          taskId:
            typeof payload.task_id === 'string' && payload.task_id.trim()
              ? payload.task_id
              : null,
          url: typeof payload.url === 'string' ? payload.url : null,
        },
      });
    })(),
  );
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  event.waitUntil(
    (async () => {
      const data =
        event.notification.data && typeof event.notification.data === 'object'
          ? event.notification.data
          : {};
      const requestId =
        typeof data.requestId === 'string' && data.requestId.trim()
          ? data.requestId.trim()
          : null;
      const taskId =
        typeof data.taskId === 'string' && data.taskId.trim()
          ? data.taskId.trim()
          : null;
      const targetRequestId = taskId ?? requestId;
      const requestedPath =
        typeof data.url === 'string' && data.url.trim()
          ? data.url.trim()
          : targetRequestId
            ? `requests/${encodeURIComponent(targetRequestId)}`
            : 'notifications';
      const basePath = BASE.pathname.endsWith('/')
        ? BASE.pathname
        : `${BASE.pathname}/`;

      const resolveAppPath = (path) => {
        try {
          let target;
          if (/^https?:\/\//i.test(path)) {
            target = new URL(path);
          } else {
            const baseWithoutTrailingSlash = basePath.slice(0, -1);
            const isBasePrefixed =
              path === baseWithoutTrailingSlash || path.startsWith(basePath);
            const relativePath = isBasePrefixed
              ? path.slice(basePath.length)
              : path.replace(/^\/+/, '');
            target = new URL(relativePath, BASE);
          }
          if (
            target.origin !== BASE.origin ||
            !target.pathname.startsWith(basePath)
          )
            return null;
          return target;
        } catch {
          return null;
        }
      };

      const fallbackPath = targetRequestId
        ? `requests/${encodeURIComponent(targetRequestId)}`
        : 'notifications';
      const target =
        resolveAppPath(requestedPath) ?? resolveAppPath(fallbackPath) ?? BASE;
      const clients = await self.clients.matchAll({
        type: 'window',
        includeUncontrolled: true,
      });
      const appClient = clients.find((client) => {
        try {
          const clientUrl = new URL(client.url);
          return (
            clientUrl.origin === BASE.origin &&
            clientUrl.pathname.startsWith(basePath)
          );
        } catch {
          return false;
        }
      });

      if (appClient) {
        if (typeof appClient.navigate === 'function')
          await appClient.navigate(target.href);
        await appClient.focus();
        return;
      }
      await self.clients.openWindow(target.href);
    })(),
  );
});
