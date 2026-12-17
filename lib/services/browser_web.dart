import 'dart:convert';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// web/notify.js: the browser's notifications, shown by Mirsal's service worker.
@JS('mirsalNotify')
external _Notify? get _js;

extension type _Notify(JSObject _) implements JSObject {
  external bool supported();
  external String permission();
  external JSPromise<JSString> ask();
  external bool focused();
  external void onAction(JSFunction fn);
  external void show(String title, String body, String tag, String data);
  external void showCall(String callId, String title, String body, String answer, String decline, bool notify);
  external void hideCall(String callId);
  external JSPromise<JSString> pushToken(String config);
  external JSPromise<JSAny?> pushOff();
}

bool get supported => _js?.supported() ?? false;

/// 'default' (not asked yet), 'granted' or 'denied'.
String get permission => _js?.permission() ?? 'denied';

Future<String> ask() async => (await _js?.ask().toDart)?.toDart ?? 'denied';

/// The page is on screen and in front.
bool get focused => _js?.focused() ?? true;

void show({required String title, required String body, required String tag, Map<String, dynamic> data = const {}}) =>
    _js?.show(title, body, tag, jsonEncode(data));

void showCall({
  required String callId,
  required String title,
  required String body,
  required String answer,
  required String decline,
  required bool notify,
}) => _js?.showCall(callId, title, body, answer, decline, notify);

void hideCall(String callId) => _js?.hideCall(callId);

/// [fn] gets 'answer', 'decline' or 'open', the call (if it is one) and what the
/// notification was about.
void onAction(void Function(String action, String callId, Map<String, dynamic> data) fn) => _js?.onAction(
  ((JSString action, JSString callId, JSString data) {
    Map<String, dynamic> d;
    try {
      d = Map<String, dynamic>.from(jsonDecode(data.toDart) as Map);
    } catch (_) {
      d = {};
    }
    fn(action.toDart, callId.toDart, d);
  }).toJS,
);

/// This browser's Firebase address for pushes, null where it can't have one.
Future<String?> pushToken(Map<String, String> config) async {
  final t = (await _js?.pushToken(jsonEncode(config)).toDart)?.toDart;
  return t == null || t.isEmpty ? null : t;
}

Future<void> pushOff() async => await _js?.pushOff().toDart;

/// What a notification clicked with Mirsal closed opened it for (?n=…), once.
String? takeLaunch() {
  final n = Uri.base.queryParameters['n'];
  if (n == null) return null;
  final u = Uri.base;
  web.window.history.replaceState(null, '', u.path + (u.hasFragment ? '#${u.fragment}' : ''));
  return n;
}
