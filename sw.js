// Service worker: keeps the app itself on the phone so it opens without internet.
// The database calls (Supabase) are never touched here; the app handles those itself.
var V = 'bfs-v2';
var FONTS = 'bfs-fonts-v1';
var SHELL = ['./', 'index.html', 'config.js', 'manifest.webmanifest', 'icon-192.png', 'icon-512.png', 'favicon.png', 'apple-touch-icon.png'];

self.addEventListener('install', function (e) {
  e.waitUntil(
    caches.open(V).then(function (c) {
      return Promise.all(SHELL.map(function (u) {
        return c.add(new Request(u, { cache: 'reload' })).catch(function () {});
      }));
    }).then(function () { return self.skipWaiting(); })
  );
});

self.addEventListener('activate', function (e) {
  e.waitUntil(
    caches.keys().then(function (keys) {
      return Promise.all(keys.filter(function (k) { return k !== V && k !== FONTS; }).map(function (k) { return caches.delete(k); }));
    }).then(function () { return self.clients.claim(); })
  );
});

function offlinePage(req) {
  return caches.match(req, { ignoreSearch: true }).then(function (m) {
    if (m) return m;
    if (req.mode === 'navigate') return caches.match('index.html').then(function (p) { return p || caches.match('./'); });
    return null;
  }).then(function (m) { return m || new Response('Offline', { status: 503, headers: { 'Content-Type': 'text/plain' } }); });
}

// Network first, so updates arrive as soon as there is internet; falls back to the saved copy.
function networkFirst(req) {
  return new Promise(function (resolve) {
    var done = false;
    var timer = setTimeout(function () {
      caches.match(req, { ignoreSearch: true }).then(function (m) {
        if (m && !done) { done = true; resolve(m); }
      });
    }, 4000);
    fetch(req).then(function (r) {
      clearTimeout(timer);
      if (r && r.ok) {
        var copy = r.clone();
        caches.open(V).then(function (c) { c.put(req, copy); });
      }
      if (!done) { done = true; resolve(r); }
    }).catch(function () {
      clearTimeout(timer);
      if (done) return;
      offlinePage(req).then(function (m) { if (!done) { done = true; resolve(m); } });
    });
  });
}

function fontsCache(req) {
  return caches.open(FONTS).then(function (c) {
    return c.match(req).then(function (m) {
      var net = fetch(req).then(function (r) { c.put(req, r.clone()); return r; }).catch(function () { return m; });
      return m || net;
    });
  });
}

self.addEventListener('fetch', function (e) {
  var req = e.request;
  if (req.method !== 'GET') return;
  var url = new URL(req.url);
  if (url.origin === self.location.origin) {
    e.respondWith(networkFirst(req));
  } else if (url.hostname === 'fonts.googleapis.com' || url.hostname === 'fonts.gstatic.com') {
    e.respondWith(fontsCache(req));
  }
});
