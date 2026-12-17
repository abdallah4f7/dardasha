import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import '../config.dart';
import 'api.dart';
import 'browser_stub.dart' if (dart.library.js_interop) 'browser_web.dart' as browser;
import 'calls.dart';
import 'push.dart';
import 'settings.dart';

/// Pushes to the browser (computer or phone), through Firebase like the phone
/// app's: they arrive with Mirsal closed, and web/sw.js shows them. Also where
/// clicks on the browser's notifications land.
class WebPush {
  WebPush._();

  static String? _token;

  /// This browser gets pushes, so web/sw.js tells about anything that arrives
  /// while the page isn't on screen.
  static bool get on => _token != null;

  static void init() {
    if (!kIsWeb) return;
    browser.onAction(_onAction);
  }

  /// After sign-in, and once notifications are allowed.
  static Future<void> register() async {
    if (!kIsWeb) return;
    _openLaunch();
    if (webFirebase == null) return;
    // Browsers only ask for permission after a click, so the first click asks.
    if (browser.supported && browser.permission == 'default') {
      if (!_asking) GestureBinding.instance.pointerRouter.addGlobalRoute(_askOnce);
      _asking = true;
      return;
    }
    if (browser.permission != 'granted') return;
    final t = await browser.pushToken(webFirebase!);
    if (t == null) return;
    _token = t;
    try {
      await db.rpc('register_push_token', params: {'t': t, 'l': _lang});
      await syncSettings();
    } catch (_) {}
  }

  static String get _lang =>
      (Settings.language.value ?? PlatformDispatcher.instance.locale.languageCode).toLowerCase().startsWith('en')
      ? 'en'
      : 'ar';

  /// Whether this browser wants calls and messages, and in which language.
  static Future<void> syncSettings() async {
    final t = _token;
    if (t == null) return;
    try {
      await db
          .from('push_tokens')
          .update({'web': true, 'lang': _lang, 'messages_on': Settings.messages, 'calls_on': Settings.calls})
          .eq('token', t);
    } catch (_) {}
  }

  /// Before sign-out, so this browser stops getting the account's pushes.
  static Future<void> unregister() async {
    final t = _token;
    if (t == null) return;
    _token = null;
    try {
      await db.from('push_tokens').delete().eq('token', t);
    } catch (_) {}
    await browser.pushOff();
  }

  static bool _asking = false;

  static void _askOnce(PointerEvent e) {
    if (e is! PointerUpEvent) return;
    _asking = false;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_askOnce);
    browser.ask().then((p) {
      if (p == 'granted') register();
    });
  }

  static void _onAction(String action, String callId, Map<String, dynamic> data) {
    if (callId.isNotEmpty) return CallService.instance.fromNotification(action, callId);
    if (action == 'open') Push.openChat(data);
  }

  static bool _launchDone = false;

  /// Mirsal opened by a click on a notification: go to what it was about.
  static void _openLaunch() {
    if (_launchDone) return;
    _launchDone = true;
    final n = browser.takeLaunch();
    if (n == null) return;
    try {
      final m = jsonDecode(n) as Map;
      final action = m['action'] as String? ?? 'open';
      final data = Map<String, dynamic>.from(m['data'] as Map? ?? {});
      // After the home page is up, so the chat opens on top of it.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Timer(
          const Duration(milliseconds: 500),
          () => _onAction(action, data['type'] == 'call' ? '${data['call_id']}' : '', data),
        );
      });
    } catch (_) {}
  }
}
