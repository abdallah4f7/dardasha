import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'api.dart';
import 'games.dart';
import 'presence.dart';
import 'push.dart';

/// An account this device has signed in to, to switch back to without a password.
class SavedAccount {
  const SavedAccount({required this.id, required this.name, this.avatarUrl, required this.refreshToken});

  final String id;
  final String name;
  final String? avatarUrl;
  final String refreshToken;

  Map<String, dynamic> toMap() => {'id': id, 'name': name, 'avatar': avatarUrl, 'refresh': refreshToken};

  static SavedAccount fromMap(Map<String, dynamic> m) => SavedAccount(
    id: m['id'] as String,
    name: m['name'] as String? ?? '',
    avatarUrl: m['avatar'] as String?,
    refreshToken: m['refresh'] as String,
  );
}

/// Keeps each signed-in account's latest session on this device. Switching sets
/// another account's session; signing out only ends the account being left.
class Accounts {
  Accounts._();

  static const _key = 'saved_accounts';
  static StreamSubscription<AuthState>? _sub;

  /// From app start: every new or refreshed session is saved.
  static void start() {
    _sub ??= db.auth.onAuthStateChange.listen((e) {
      final s = e.session;
      if (s?.refreshToken != null) _remember(s!.user.id, s.refreshToken!);
    });
  }

  static Future<List<SavedAccount>> all() async {
    final p = await SharedPreferences.getInstance();
    try {
      return [
        for (final m in jsonDecode(p.getString(_key) ?? '[]') as List)
          SavedAccount.fromMap(Map<String, dynamic>.from(m as Map)),
      ];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(List<SavedAccount> list) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode([for (final a in list) a.toMap()]));
  }

  static Future<void> _remember(String id, String refreshToken) async {
    final list = await all();
    final i = list.indexWhere((a) => a.id == id);
    final old = i < 0 ? null : list[i];
    final me = await Api.profile(id).catchError((_) => null);
    final a = SavedAccount(
      id: id,
      name: me?.displayName ?? old?.name ?? '',
      avatarUrl: me?.avatarUrl ?? old?.avatarUrl,
      refreshToken: refreshToken,
    );
    i < 0 ? list.add(a) : list[i] = a;
    await _write(list);
  }

  static Future<void> forget(String id) async => _write((await all()).where((a) => a.id != id).toList());

  /// Moves to [a]. Throws if its session ended elsewhere; it is then forgotten.
  static Future<void> switchTo(SavedAccount a) async {
    if (db.auth.currentUser != null) {
      await Peers.instance.leave();
      await Games.stopWatcher();
    }
    try {
      await db.auth.setSession(a.refreshToken);
    } catch (_) {
      await forget(a.id);
      rethrow;
    }
  }

  /// Ends this account's session here, and moves to another saved one if any.
  static Future<void> signOut() async {
    final me = db.auth.currentUser?.id;
    await Peers.instance.leave();
    await Games.stopWatcher();
    await Push.unregister();
    if (me != null) await forget(me);
    await db.auth.signOut();
    for (final a in await all()) {
      try {
        return await switchTo(a);
      } catch (_) {}
    }
  }

  /// Deletes this account and everything in it for good.
  static Future<void> deleteMine() async {
    final me = db.auth.currentUser?.id;
    await Push.unregister();
    await db.rpc('delete_my_account');
    if (me != null) await forget(me);
    try {
      await db.auth.signOut();
    } catch (_) {} // the session went with the account
  }
}
