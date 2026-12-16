import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

/// The browser's own notifications (Windows, Mac and Android show them like any app's).
bool get supported => globalContext.has('Notification');

/// 'default' (not asked yet), 'granted' or 'denied'.
String get permission => supported ? web.Notification.permission : 'denied';

Future<void> ask() async {
  if (!supported || web.Notification.permission != 'default') return;
  try {
    await web.Notification.requestPermission().toDart;
  } catch (_) {}
}

void show({required String title, required String body, required String tag, required void Function() onTap}) {
  if (permission != 'granted') return;
  final n = web.Notification(title, web.NotificationOptions(body: body, tag: tag, icon: 'icons/Icon-192.png?v=2'));
  n.onclick = ((web.Event _) {
    web.window.focus();
    n.close();
    onTap();
  }).toJS;
}
