// Only for the incoming-call notification's Answer and Decline (see call_alert.js).
self.addEventListener('install', function () { self.skipWaiting(); });
self.addEventListener('activate', function (e) { e.waitUntil(self.clients.claim()); });

self.addEventListener('notificationclick', function (e) {
  var n = e.notification;
  n.close();
  var action = e.action || 'open';
  new BroadcastChannel('mirsal-call').postMessage({ action: action, callId: n.data && n.data.callId });
  if (action === 'decline') return;
  e.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(function (list) {
      var c = list.find(function (c) { return c.url.indexOf('/app/') >= 0; }) || list[0];
      if (c) return c.focus();
    })
  );
});
