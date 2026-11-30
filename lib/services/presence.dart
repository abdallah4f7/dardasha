import 'dart:async';

import 'package:flutter/widgets.dart';

import 'api.dart';

/// Someone's online state, as far as they and the viewer allow it.
class LastSeen {
  const LastSeen(this.online, this.at);

  final bool online;
  final DateTime at;
}

/// How far one of my messages got: on the server, on their phone, read.
enum Receipt { sent, delivered, read }

/// This device's part in ticks, online / last seen and blocking: says it is here
/// while the app is open, marks chats delivered and read, and keeps who I blocked.
class Peers with WidgetsBindingObserver {
  Peers._();

  static final instance = Peers._();

  static const _beatEvery = Duration(minutes: 1);

  Timer? _beat;
  bool _running = false;

  /// People I blocked.
  static Set<String> blocked = {};

  /// My privacy choices; hiding mine also hides other people's from me.
  static bool hideRead = false;
  static bool hideSeen = false;

  static final changed = ValueNotifier(0);

  Future<void> start() async {
    if (!_running) {
      _running = true;
      WidgetsBinding.instance.addObserver(this);
      _beat = Timer.periodic(_beatEvery, (_) {
        if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _here(true);
      });
    }
    _here(true);
    markDelivered();
    try {
      final (me, blocks) = await (
        db.from('profiles').select('hide_read, hide_seen').eq('id', myId).single(),
        db.from('blocks').select('blocked'),
      ).wait;
      hideRead = me['hide_read'] == true;
      hideSeen = me['hide_seen'] == true;
      blocked = {for (final r in blocks) r['blocked'] as String};
      changed.value++;
    } catch (_) {}
  }

  void stop() {
    if (!_running) return;
    _running = false;
    WidgetsBinding.instance.removeObserver(this);
    _beat?.cancel();
    _beat = null;
    blocked = {};
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (db.auth.currentUser == null) return;
    if (state == AppLifecycleState.resumed) {
      _here(true);
      markDelivered();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      _here(false);
    }
  }

  void _here(bool here) {
    if (db.auth.currentUser == null) return;
    db.rpc('touch', params: {'here': here}).then((_) {}, onError: (_) {});
  }

  /// Before signing out, so the account doesn't look online for two more minutes.
  Future<void> leave() async {
    try {
      await db.rpc('touch', params: {'here': false});
    } catch (_) {}
  }

  /// My phone has the messages of every chat (one tick becomes two for their senders).
  static void markDelivered() {
    if (db.auth.currentUser == null) return;
    db.rpc('mark_delivered').then((_) {}, onError: (_) {});
  }

  /// I've seen this chat up to now.
  static void markRead(String conversationId) {
    db.rpc('mark_read', params: {'conv': conversationId}).then((_) {}, onError: (_) {});
  }

  /// Online and last seen of these people; those who hide it are left out.
  static Future<Map<String, LastSeen>> of(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return {};
    try {
      final rows = await db.rpc('presence_of', params: {'ids': list}) as List;
      return {
        for (final r in rows.cast<Map>())
          r['user_id'] as String: LastSeen(r['online'] == true, DateTime.parse(r['seen_at'] as String).toLocal()),
      };
    } catch (_) {
      return {};
    }
  }

  static Future<void> block(String userId) async {
    await db.from('blocks').upsert({'blocked': userId});
    blocked = {...blocked, userId};
    changed.value++;
  }

  static Future<void> unblock(String userId) async {
    await db.from('blocks').delete().eq('blocker', myId).eq('blocked', userId);
    blocked = {...blocked}..remove(userId);
    changed.value++;
  }

  /// 'me' when I blocked the other person in this one-to-one chat, 'them' when they blocked me.
  static Future<String?> blockIn(String conversationId) async {
    try {
      return await db.rpc('dm_block', params: {'conv': conversationId}) as String?;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setHideRead(bool hide) async {
    await db.from('profiles').update({'hide_read': hide}).eq('id', myId);
    hideRead = hide;
    changed.value++;
  }

  static Future<void> setHideSeen(bool hide) async {
    await db.from('profiles').update({'hide_seen': hide}).eq('id', myId);
    hideSeen = hide;
    changed.value++;
  }

  /// How far a message sent at [sentAt] got with everyone else in the chat:
  /// the least of them, as in group chats a message is read when all have read it.
  static Receipt receipt(DateTime sentAt, Iterable<({DateTime? delivered, DateTime? read})> others) {
    if (others.isEmpty) return Receipt.sent;
    bool all(DateTime? Function(({DateTime? delivered, DateTime? read})) f) =>
        others.every((o) => f(o) != null && !f(o)!.isBefore(sentAt));
    if (!hideRead && all((o) => o.read)) return Receipt.read;
    if (all((o) => o.delivered) || all((o) => o.read)) return Receipt.delivered;
    return Receipt.sent;
  }
}
