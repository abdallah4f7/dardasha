import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../l10n.dart';
import '../widgets/common.dart';
import 'api.dart';
import 'presence.dart';
import 'push.dart';
import 'settings.dart';
import 'browser_stub.dart' if (dart.library.js_interop) 'browser_web.dart' as browser;
import 'web_push.dart';

/// New messages as browser notifications, in the browser and the Windows app, while
/// the page is open: for any chat but the one being looked at, and for that one too
/// while its reader is away. Where the browser gets pushes (web_push.dart), only
/// while the page is on screen: otherwise web/sw.js shows the push.
class WebAlerts {
  WebAlerts._();

  static RealtimeChannel? _channel;
  static GlobalKey<NavigatorState>? _nav;
  static final Map<String, Map<String, dynamic>> _chats = {};

  static void start(GlobalKey<NavigatorState> nav) {
    if (!kIsWeb || !browser.supported || _channel != null) return;
    _nav = nav;
    // Browsers only ask for permission after a click, so the first click asks.
    if (browser.permission == 'default') GestureBinding.instance.pointerRouter.addGlobalRoute(_askOnce);
    _channel = db
        .channel('alerts:$myId')
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'messages',
          callback: (p) => _arrived(p.newRecord),
        )
        .subscribe();
  }

  static void stop() {
    if (_channel != null) db.removeChannel(_channel!);
    _channel = null;
    _chats.clear();
  }

  static void _askOnce(PointerEvent e) {
    if (e is! PointerUpEvent) return;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_askOnce);
    browser.ask().then((p) {
      if (p == 'granted') WebPush.register();
    });
  }

  static Future<void> _arrived(Map<String, dynamic> m) async {
    final sender = m['sender_id'] as String?;
    final chat = m['conversation_id'] as String?;
    if (sender == null || chat == null || sender == myId || m['type'] == 'call') return;
    if (!Settings.messages || Peers.blocked.contains(sender) || browser.permission != 'granted') return;
    // Looking at this chat right now: it makes its own small sound instead.
    if (chat == Push.openConversation && Peers.instance.active) return;
    if (WebPush.on && !browser.focused) return;
    final context = _nav?.currentContext;
    final l = context != null ? L.of(context) : L(true);
    try {
      final c = _chats[chat] ??= await db
          .from('conversations')
          .select('is_group, name, is_status')
          .eq('id', chat)
          .single();
      if (c['is_status'] == true) return;
      final who = (await Api.profile(sender))?.displayName ?? '';
      final group = c['is_group'] == true;
      final text = lastMessageLabel(l, m['type'] as String?, m['content'] as String?);
      browser.show(
        title: group ? (c['name'] as String? ?? '') : who,
        body: group ? '$who: $text' : text,
        tag: chat,
        data: {
          'type': 'message',
          'conversation_id': chat,
          'is_group': '$group',
          'chat_title': group ? (c['name'] as String? ?? '') : '',
        },
      );
    } catch (_) {}
  }
}
