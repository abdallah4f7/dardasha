import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../config.dart';
import 'api.dart';
import 'games_web_stub.dart' if (dart.library.js_interop) 'games_web.dart' as web;

/// What someone is playing, and on what.
class Activity {
  const Activity(this.game, this.device);

  final String game;

  /// 'phone', 'pc' or 'console'.
  final String device;
}

/// Telling friends and group mates what I'm playing. Off until turned on.
/// The phone finds the game in the background (Android, with usage access), the
/// Windows app finds it on the computer, and anyone can type one in.
class Games {
  Games._();

  static const _channel = MethodChannel('dardasha/games');

  static bool share = false;
  static final changed = ValueNotifier(0);

  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Phones that can find the game by themselves.
  static bool get canWatchPhone => _android;

  /// After sign-in: picks up the setting and, if it's on, the phone's watcher.
  static Future<void> load() async {
    try {
      final me = await db.from('profiles').select('share_games').eq('id', myId).single();
      share = me['share_games'] == true;
      changed.value++;
    } catch (_) {}
    web.listenForPcGames(reportPc);
    if (share) await _startWatcher();
  }

  /// Turns sharing on or off; on a phone, on also starts looking for games.
  static Future<void> setShare(bool on) async {
    await db.rpc('set_share_games', params: {'share': on});
    share = on;
    changed.value++;
    if (on) {
      await _startWatcher();
    } else if (_android) {
      await _channel.invokeMethod('stop').catchError((_) => null);
    }
  }

  /// Usage access lets the phone see which app is open; the person grants it in Android's settings.
  static Future<bool> hasUsageAccess() async =>
      _android && (await _channel.invokeMethod<bool>('hasAccess').catchError((_) => false) ?? false);

  static Future<void> openUsageAccess() => _channel.invokeMethod('openAccess');

  static Future<void> _startWatcher() async {
    if (!_android || !await hasUsageAccess()) return;
    try {
      final key = await db.rpc('make_activity_key') as String;
      await _channel.invokeMethod('start', {'url': supabaseUrl, 'apiKey': supabasePublishableKey, 'key': key});
    } catch (_) {}
  }

  /// Before signing out or switching account: the watcher speaks for this account only.
  static Future<void> stopWatcher() async {
    share = false;
    if (_android) await _channel.invokeMethod('stop').catchError((_) => null);
  }

  /// Back from Android's settings with access granted: start looking.
  static Future<void> resumeWatcher() async {
    if (share) await _startWatcher();
  }

  /// A game typed in by hand; null clears it. It lasts six hours.
  static Future<void> setManual(String? game, String device) =>
      db.rpc('set_activity', params: {'game': game, 'device': device, 'auto': false});

  /// From the Windows app, which watches the computer's running programs.
  static Future<void> reportPc(String? game) async {
    if (!share || db.auth.currentUser == null) return;
    try {
      await db.rpc('set_activity', params: {'game': game, 'device': 'pc', 'auto': true});
    } catch (_) {}
  }

  /// What these people are playing, for those who share it with me.
  static Future<Map<String, Activity>> of(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    if (list.isEmpty) return {};
    try {
      final rows = await db.rpc('activity_of', params: {'ids': list}) as List;
      return {
        for (final r in rows.cast<Map>()) r['user_id'] as String: Activity(r['game'] as String, r['device'] as String),
      };
    } catch (_) {
      return {};
    }
  }
}
