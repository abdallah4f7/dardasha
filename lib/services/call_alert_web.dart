import 'dart:js_interop';

/// web/call_alert.js: the incoming-call notification with Answer and Decline.
@JS('mirsalCall')
external _CallAlert? get _js;

extension type _CallAlert(JSObject _) implements JSObject {
  external void show(String callId, String title, String body, String answer, String decline, String icon);
  external void hide(String callId);
  external void onAction(JSFunction fn);
}

void show({
  required String callId,
  required String title,
  required String body,
  required String answer,
  required String decline,
}) => _js?.show(callId, title, body, answer, decline, 'icons/Icon-192.png?v=2');

void hide(String callId) => _js?.hide(callId);

/// [fn] gets 'answer', 'decline' or 'open' (the notification itself), and the call.
void onAction(void Function(String action, String callId) fn) =>
    _js?.onAction(((JSString action, JSString? callId) => fn(action.toDart, callId?.toDart ?? '')).toJS);
