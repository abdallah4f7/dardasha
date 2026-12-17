// The site's notifications. A service worker (sw.js) shows them: phones' browsers
// show no other kind, only its notifications can have buttons (Answer, Decline),
// and it also shows the pushes that arrive while Mirsal is closed. Whatever is
// clicked comes back to the page through onAction.
(function () {
  var ICON = 'icons/Icon-192.png?v=2';
  var FIREBASE = 'https://www.gstatic.com/firebasejs/10.14.1/';
  var electron = /Electron/.test(navigator.userAgent);
  var hasWorker = 'serviceWorker' in navigator && !electron;

  // Its own scope, so it never touches the app's pages.
  var ready = hasWorker
    ? navigator.serviceWorker.register('sw.js', { scope: './sw/' }).catch(function () { return null; })
    : Promise.resolve(null);
  if (hasWorker) {
    // 1.6.1's worker, which only did calls; sw.js does everything now.
    navigator.serviceWorker.getRegistrations().then(function (rs) {
      rs.forEach(function (r) { if (/\/call_sw\/$/.test(r.scope)) r.unregister(); });
    }).catch(function () {});
  }

  function activated(r) {
    return new Promise(function (done) {
      if (!r) return done(null);
      if (r.active) return done(r);
      var w = r.installing || r.waiting;
      if (!w) return done(null);
      w.addEventListener('statechange', function () { if (w.state === 'activated') done(r); });
    });
  }

  var handler = null;
  function deliver(a) {
    if (handler && a) handler(a.action || 'open', a.callId || '', JSON.stringify(a.data || {}));
  }
  if ('BroadcastChannel' in window) {
    new BroadcastChannel('mirsal').onmessage = function (e) { deliver(e.data); };
  }

  var plain = {}; // tag → notification, where there is no service worker
  function show(title, opts) {
    return ready.then(activated).then(function (r) {
      if (!r) throw new Error('no worker');
      return r.showNotification(title, opts);
    }).catch(function () {
      try {
        var o = Object.assign({}, opts);
        delete o.actions; // only a service worker's notifications may have buttons
        var n = new Notification(title, o);
        plain[o.tag] = n;
        n.onclick = function () {
          window.focus();
          n.close();
          deliver({ action: 'open', callId: (o.data || {}).call_id, data: o.data });
        };
      } catch (_) {}
    });
  }

  function close(tag) {
    if (plain[tag]) plain[tag].close();
    delete plain[tag];
    ready.then(function (r) {
      if (r) return r.getNotifications({ tag: tag }).then(function (ns) { ns.forEach(function (n) { n.close(); }); });
    }).catch(function () {});
  }

  var flash = null;
  var title0 = null;
  function startFlash(text) {
    stopFlash();
    title0 = document.title;
    var on = false;
    flash = setInterval(function () {
      on = !on;
      document.title = on ? '📞 ' + text : title0;
    }, 1000);
  }
  function stopFlash() {
    if (flash) clearInterval(flash);
    flash = null;
    if (title0 !== null) document.title = title0;
    title0 = null;
  }

  var messaging = null;

  window.mirsalNotify = {
    supported: function () { return 'Notification' in window; },
    permission: function () { return 'Notification' in window ? Notification.permission : 'denied'; },
    ask: function () {
      if (!('Notification' in window)) return Promise.resolve('denied');
      return Promise.resolve(Notification.requestPermission()).catch(function () { return 'denied'; });
    },
    // Looked at right now (the tab on screen and its window in front).
    focused: function () { return !document.hidden && document.hasFocus(); },
    onAction: function (fn) { handler = fn; },

    show: function (title, body, tag, data) {
      if (this.permission() !== 'granted') return;
      show(title, { body: body, tag: tag, icon: ICON, renotify: true, data: JSON.parse(data) });
    },

    // A call ringing in: the tab's title flashes, and while the page isn't looked
    // at, a notification with Answer and Decline stays up until it stops ringing.
    showCall: function (callId, title, body, answer, decline, notify) {
      startFlash(title);
      if (!notify || this.focused() || this.permission() !== 'granted') return;
      show(title, {
        body: body,
        tag: 'call-' + callId,
        icon: ICON,
        requireInteraction: true,
        renotify: true,
        data: { type: 'call', call_id: callId },
        actions: [
          { action: 'answer', title: answer },
          { action: 'decline', title: decline },
        ],
      });
    },
    hideCall: function (callId) {
      stopFlash();
      close('call-' + callId);
    },

    // This browser's Firebase address for pushes, '' where it can't have one.
    pushToken: function (config) {
      if (!hasWorker || !('PushManager' in window)) return Promise.resolve('');
      return ready.then(activated).then(function (r) {
        if (!r) return '';
        return Promise.all([import(FIREBASE + 'firebase-app.js'), import(FIREBASE + 'firebase-messaging.js')])
          .then(function (m) {
            var app = m[0].getApps().length ? m[0].getApp() : m[0].initializeApp(JSON.parse(config));
            messaging = m[1].getMessaging(app);
            return m[1].getToken(messaging, { serviceWorkerRegistration: r });
          });
      }).catch(function (e) {
        console.warn('push', e);
        return '';
      });
    },
    pushOff: function () {
      if (!messaging) return Promise.resolve();
      return import(FIREBASE + 'firebase-messaging.js')
        .then(function (m) { return m.deleteToken(messaging); })
        .catch(function () {});
    },
  };
})();
