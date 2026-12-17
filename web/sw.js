// Mirsal's notifications in the browser (see notify.js).
//
// Pushes come from the Supabase `push` function through Firebase, as data only,
// so this worker decides: nothing while Mirsal is on screen (the page tells about
// it itself), otherwise a notification. A call's notification has Answer and
// Decline and stays up until the call stops ringing.
var APP = new URL('./', self.location).href; // the app's address, where sw.js is
var ICON = new URL('icons/Icon-192.png?v=2', APP).href;
var SUPABASE = 'https://ltoemjqnzpivziwmxpjk.supabase.co';
var KEY = 'sb_publishable_HavSYRclIqO0V8R_dAtnZQ_UjlO75JW';

self.addEventListener('install', function () { self.skipWaiting(); });
self.addEventListener('activate', function (e) { e.waitUntil(self.clients.claim()); });

function windows() {
  return self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(function (list) {
    return list.filter(function (c) { return c.url.indexOf(APP) === 0; });
  });
}

self.addEventListener('push', function (e) {
  var msg = {};
  try { msg = e.data.json(); } catch (_) {}
  var d = msg.data || msg;
  e.waitUntil(onPush(d));
});

function onPush(d) {
  if (d.type === 'call_end') {
    return self.registration.getNotifications({ tag: 'call-' + d.call_id }).then(function (ns) {
      ns.forEach(function (n) { n.close(); });
    });
  }
  return windows().then(function (wins) {
    var onScreen = wins.some(function (w) { return w.focused && w.visibilityState === 'visible'; });
    if (onScreen || !d.title) return;
    if (d.type === 'call') {
      return self.registration.showNotification(d.title, {
        body: d.body,
        tag: 'call-' + d.call_id,
        icon: ICON,
        requireInteraction: true,
        renotify: true,
        vibrate: [800, 400, 800, 400, 800],
        data: d,
        actions: [
          { action: 'answer', title: d.answer || 'Answer' },
          { action: 'decline', title: d.decline || 'Decline' },
        ],
      });
    }
    return self.registration.showNotification(d.title, {
      body: d.body,
      tag: d.tag || d.type,
      icon: ICON,
      renotify: true,
      data: d,
    });
  });
}

// Decline with Mirsal closed: tells the caller (and this account's other open
// pages) straight through Supabase, as the phone app's Decline button does.
function reject(d) {
  function signal(topic, to, from) {
    return { topic: 'calls:' + topic, event: 'signal', payload: { data: { type: 'reject', callId: d.call_id, to: to, from: from } } };
  }
  return fetch(SUPABASE + '/realtime/v1/api/broadcast', {
    method: 'POST',
    headers: { apikey: KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ messages: [signal(d.caller, d.caller, d.callee), signal(d.callee, d.callee, d.caller)] }),
  }).catch(function () {});
}

self.addEventListener('notificationclick', function (e) {
  e.notification.close();
  e.waitUntil(onClick(e.notification.data || {}, e.action || 'open'));
});

function onClick(d, action) {
  var call = d.type === 'call' ? d.call_id : '';
  return windows().then(function (wins) {
    if (wins.length) {
      new BroadcastChannel('mirsal').postMessage({ action: action, callId: call, data: d });
      if (action !== 'decline') return wins[0].focus();
      return;
    }
    if (action === 'decline') return d.caller ? reject(d) : undefined;
    // Mirsal closed: open it on what the notification is about.
    var q = encodeURIComponent(JSON.stringify({ action: action, data: d }));
    return self.clients.openWindow(APP + '?n=' + q);
  });
}
