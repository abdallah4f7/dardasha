import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A notification sound: one of Dardasha's own ([builtIn]) or one picked from
/// the phone's sounds. Android fixes a channel's sound when it is created, so
/// each sound gets its own channel.
class Tone {
  const Tone(this.id) : uri = null, title = null;
  const Tone.phone(this.uri, this.title) : id = null;

  /// One of [builtIn]; null for a phone sound.
  final String? id;

  /// The phone sound's address (content://…) and its name as the phone shows it.
  final String? uri;
  final String? title;

  static const dardasha = Tone('dardasha');
  static const builtIn = [dardasha, Tone('pop'), Tone('bell'), Tone('bubble'), Tone('chime')];

  /// The first channel kept Dardasha's original id, so phones that already had it keep their settings.
  String get channel => id == 'dardasha' ? 'messages_v2' : (id != null ? 'msg_$id' : 'msg_phone_${_hash(uri!)}');

  /// The res/raw file Android plays, for Dardasha's own sounds.
  String? get raw => id == null ? null : (id == 'dardasha' ? 'dardasha_message' : 'tone_$id');

  /// For playing a sample in the app.
  String? get asset => id == null ? null : 'assets/sounds/tone_$id.wav';

  static String _hash(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    return h.toRadixString(16);
  }

  Map<String, dynamic> toMap() => id != null ? {'id': id} : {'uri': uri, 'title': title};

  static Tone fromMap(Map<String, dynamic>? m) {
    if (m == null) return dardasha;
    if (m['uri'] is String) return Tone.phone(m['uri'] as String, m['title'] as String? ?? '');
    final id = m['id'] as String?;
    return builtIn.firstWhere((t) => t.id == id, orElse: () => dardasha);
  }

  @override
  bool operator ==(Object other) =>
      other is Tone && other.runtimeType == runtimeType && other.id == id && other.uri == uri;

  @override
  int get hashCode => Object.hash(runtimeType, id, uri);
}

/// A ringtone for incoming calls: one of Dardasha's own ([builtIn]) or the
/// phone's. Like message sounds, each gets its own notification channel.
class Ring extends Tone {
  const Ring(super.id);
  const Ring.phone(super.uri, super.title) : super.phone();

  static const dardasha = Ring('dardasha');
  static const builtIn = [
    dardasha,
    Ring('line'),
    Ring('digital'),
    Ring('knock'),
    Ring('pulse'),
    Ring('classic'),
    Ring('marimba'),
    Ring('soft'),
  ];

  /// The first keeps the calls channel phones already have.
  @override
  String get channel => id == 'dardasha' ? 'calls_v2' : (id != null ? 'call_$id' : 'call_phone_${Tone._hash(uri!)}');

  @override
  String? get raw => id == null ? null : (id == 'dardasha' ? 'dardasha_ring' : 'ring_$id');

  @override
  String? get asset => id == null ? null : (id == 'dardasha' ? 'assets/sounds/ring.wav' : 'assets/sounds/ring_$id.wav');

  static Ring fromMap(Map<String, dynamic>? m) {
    if (m == null) return dardasha;
    if (m['uri'] is String) return Ring.phone(m['uri'] as String, m['title'] as String? ?? '');
    final id = m['id'] as String?;
    return builtIn.firstWhere((t) => t.id == id, orElse: () => dardasha);
  }
}

/// This device's choices: look, language and notifications. Kept on the device;
/// the notification ones are also copied to this phone's push token (see Push).
class Settings {
  Settings._();

  static SharedPreferences? _prefs;

  static final theme = ValueNotifier(ThemeMode.system);

  /// 'ar', 'en', or null to follow the phone.
  static final language = ValueNotifier<String?>(null);

  static bool messages = true;
  static bool calls = true;
  static Tone tone = Tone.dardasha;
  static Ring ring = Ring.dardasha;

  /// Someone's own sound, by user id.
  static Map<String, Tone> people = {};

  /// Someone's own ringtone, by user id.
  static Map<String, Ring> ringPeople = {};

  /// [fresh] re-reads the phone's copy, for a background isolate the app may have changed since.
  static Future<void> load({bool fresh = false}) async {
    final p = _prefs = await SharedPreferences.getInstance();
    if (fresh) await p.reload();
    theme.value = ThemeMode.values.asNameMap()[p.getString('theme')] ?? ThemeMode.system;
    language.value = p.getString('language');
    messages = p.getBool('notify_messages') ?? true;
    calls = p.getBool('notify_calls') ?? true;
    tone = Tone.fromMap(_json(p.getString('tone')));
    ring = Ring.fromMap(_json(p.getString('ring')));
    ringPeople = {
      for (final e in (_json(p.getString('people_rings')) ?? {}).entries)
        e.key: Ring.fromMap(Map<String, dynamic>.from(e.value as Map)),
    };
    people = {
      for (final e in (_json(p.getString('people_tones')) ?? {}).entries)
        e.key: Tone.fromMap(Map<String, dynamic>.from(e.value as Map)),
    };
  }

  static Map<String, dynamic>? _json(String? s) {
    if (s == null) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(s) as Map);
    } catch (_) {
      return null;
    }
  }

  static Future<void> setTheme(ThemeMode m) async {
    theme.value = m;
    await _prefs?.setString('theme', m.name);
  }

  static Future<void> setLanguage(String? code) async {
    language.value = code;
    code == null ? await _prefs?.remove('language') : await _prefs?.setString('language', code);
  }

  /// After any notification choice changes.
  static Future<void> saveNotifications() async {
    final p = _prefs;
    if (p == null) return;
    await p.setBool('notify_messages', messages);
    await p.setBool('notify_calls', calls);
    await p.setString('tone', jsonEncode(tone.toMap()));
    await p.setString('ring', jsonEncode(ring.toMap()));
    await p.setString('people_rings', jsonEncode({for (final e in ringPeople.entries) e.key: e.value.toMap()}));
    await p.setString('people_tones', jsonEncode({for (final e in people.entries) e.key: e.value.toMap()}));
  }

  /// The sound for a message from [senderId].
  static Tone toneFor(String? senderId) => people[senderId] ?? tone;

  /// The ringtone for a call from [callerId].
  static Ring ringFor(String? callerId) => ringPeople[callerId] ?? ring;
}
