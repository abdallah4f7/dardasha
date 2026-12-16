// An incoming call while the page is in the background: a notification that stays up
// with Answer and Decline, and the tab's title flashing. Buttons on a notification
// need a service worker (call_sw.js); where there is none, a plain one that opens the call.
(function () {
  var reg = null;
  var electron = /Electron/.test(navigator.userAgent);
  if ('serviceWorker' in navigator && !electron) {
    // Its own scope, so it never touches the app's pages.
    navigator.serviceWorker.register('call_sw.js', { scope: './call_sw/' })
      .then(function (r) { reg = r; })
      .catch(function () {});
  }

  var handler = null;
  if ('BroadcastChannel' in window) {
    new BroadcastChannel('mirsal-call').onmessage = function (e) {
      if (handler && e.data) handler(e.data.action, e.data.callId);
    };
  }

  var plain = null;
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

  function showPlain(title, opts, callId) {
    try {
      var o = Object.assign({}, opts);
      delete o.actions; // only a service worker's notifications may have buttons
      plain = new Notification(title, o);
      plain.onclick = function () {
        window.focus();
        plain.close();
        if (handler) handler('open', callId);
      };
    } catch (_) {}
  }

  window.mirsalCall = {
    onAction: function (fn) { handler = fn; },

    show: function (callId, title, body, answer, decline, icon) {
      startFlash(title);
      var away = document.hidden || !document.hasFocus();
      if (!away || !('Notification' in window) || Notification.permission !== 'granted') return;
      var opts = {
        body: body,
        tag: 'call-' + callId,
        icon: icon,
        requireInteraction: true, // stays until answered, declined or the call stops
        renotify: true,
        data: { callId: callId },
        actions: [
          { action: 'answer', title: answer },
          { action: 'decline', title: decline },
        ],
      };
      var w = reg && reg.active;
      if (w) {
        reg.showNotification(title, opts).catch(function () { showPlain(title, opts, callId); });
      } else {
        showPlain(title, opts, callId);
      }
    },

    hide: function (callId) {
      stopFlash();
      if (plain) plain.close();
      plain = null;
      if (reg) {
        reg.getNotifications({ tag: 'call-' + callId })
          .then(function (ns) { ns.forEach(function (n) { n.close(); }); })
          .catch(function () {});
      }
    },
  };
})();
