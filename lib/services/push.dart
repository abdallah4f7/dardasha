import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:device_state/device_state.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../pages/chat_page.dart';
import '../pages/friends_page.dart';
import '../pages/reports_page.dart';
import 'api.dart';
import 'calls.dart';
import 'presence.dart';
import 'settings.dart';
import 'web_push.dart';

const _callNotificationId = 7;
const _flagInsistent = 4; // Android Notification.FLAG_INSISTENT: keep ringing

// Android fixes a channel's sound when it is created, so Dardasha's own tones got
// new channel ids. Channels come from Tone.channel and Ring.channel.

/// Runs in its own isolate when a push arrives while the app is closed or in the background.
/// Message pushes are shown by Android itself; calls are data-only so they can ring.
@pragma('vm:entry-point')
Future<void> _onBackgroundPush(RemoteMessage m) async {
  switch (m.data['type']) {
    case 'call':
      await Settings.load(fresh: true); // the ringtone may have changed since this isolate started
      await Push._initLocal();
      await Push._showCall(m.data);
    case 'call_end':
      await Push._initLocal();
      await Push.cancelCall();
  }
}

/// "Decline" on the call notification, handled without opening the app: tells
/// the caller, and this phone's own app in case it is running in the background.
@pragma('vm:entry-point')
Future<void> _onBackgroundAction(NotificationResponse r) async {
  if (r.actionId != 'decline') return;
  final d = Push._decode(r.payload);
  final callId = d['call_id'], from = d['from'], to = d['to'];
  if (callId == null || from == null || to == null) return;
  Map<String, dynamic> reject(String topic, String target, String sender) => {
    'topic': 'calls:$topic',
    'event': 'signal',
    'payload': {
      'data': {'type': 'reject', 'callId': callId, 'to': target, 'from': sender},
    },
  };
  try {
    await http.post(
      Uri.parse('$supabaseUrl/realtime/v1/api/broadcast'),
      headers: {'apikey': supabasePublishableKey, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'messages': [reject(from, from, to), reject(to, to, from)],
      }),
    );
  } catch (_) {}
}

/// Push notifications through Firebase Cloud Messaging. The `push` Supabase
/// function decides who gets notified and sends them; the app only registers
/// its token, asks the function to notify, and displays/opens notifications.
class Push {
  static final _local = FlutterLocalNotificationsPlugin();
  static late GlobalKey<NavigatorState> _navigatorKey;
  static bool _ready = false;
  static bool _handledLaunch = false;
  static StreamSubscription<String>? _tokenSub;

  /// Whether this device gets push notifications at all (Android with Firebase set up).
  static bool get available => _ready;

  /// The chat on screen right now; its messages don't need a notification.
  static String? openConversation;

  static bool get _isAr => (Settings.language.value ?? Platform.localeName).toLowerCase().startsWith('ar');

  static AndroidNotificationSound _sound(Tone t) =>
      t.raw != null ? RawResourceAndroidNotificationSound(t.raw) : UriAndroidNotificationSound(t.uri!);

  static String _channelName(Tone t) {
    if (t is Ring) {
      const rings = {
        'line': ('خط هاتف', 'Phone line'),
        'digital': ('رقمي', 'Digital'),
        'knock': ('طرق باب', 'Knocking'),
        'pulse': ('نبضات', 'Pulses'),
        'classic': ('تلفون قديم', 'Old phone'),
        'marimba': ('ماريمبا', 'Marimba'),
        'soft': ('هادئة', 'Soft'),
      };
      final calls = _isAr ? 'المكالمات' : 'Calls';
      if (t.id == 'dardasha') return calls;
      final name = t.id != null ? (_isAr ? rings[t.id]!.$1 : rings[t.id]!.$2) : t.title ?? '';
      return '$calls · $name';
    }
    const names = {
      'pop': ('نقرة', 'Pop'),
      'bell': ('جرس', 'Bell'),
      'bubble': ('فقاعات', 'Bubbles'),
      'chime': ('رنّة', 'Chime'),
    };
    final messages = _isAr ? 'الرسائل' : 'Messages';
    if (t.id == 'dardasha') return messages;
    final name = t.id != null ? (_isAr ? names[t.id]!.$1 : names[t.id]!.$2) : t.title ?? '';
    return '$messages · $name';
  }

  /// Makes sure the phone has [t]'s channel, so a push naming it plays its sound.
  static Future<void> ensureChannel(Tone t) async {
    await _local
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(
          t is Ring
              ? AndroidNotificationChannel(
                  t.channel,
                  _channelName(t),
                  importance: Importance.max,
                  sound: _sound(t),
                  audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
                )
              : AndroidNotificationChannel(t.channel, _channelName(t), importance: Importance.high, sound: _sound(t)),
        );
  }

  static Future<void> init(GlobalKey<NavigatorState> navigatorKey) async {
    _navigatorKey = navigatorKey;
    if (firebaseOptions == null || kIsWeb || !Platform.isAndroid) return;
    try {
      await Firebase.initializeApp(options: firebaseOptions);
      FirebaseMessaging.onBackgroundMessage(_onBackgroundPush);
      await _initLocal(onTap: (r) => _open(_decode(r.payload), action: r.actionId));
      FirebaseMessaging.onMessage.listen(_onForeground);
      FirebaseMessaging.onMessageOpenedApp.listen((m) => _open(m.data));
      _ready = true;
    } catch (_) {}
  }

  static Future<void> _initLocal({DidReceiveNotificationResponseCallback? onTap}) async {
    await _local.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_notification')),
      onDidReceiveNotificationResponse: onTap,
      onDidReceiveBackgroundNotificationResponse: _onBackgroundAction,
    );
    final android = _local.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    for (final old in const ['messages', 'calls']) {
      await android?.deleteNotificationChannel(channelId: old);
    }
    for (final t in {
      ...Tone.builtIn,
      Settings.tone,
      ...Settings.people.values,
      Ring.dardasha,
      Settings.ring,
      ...Settings.ringPeople.values,
    }) {
      await ensureChannel(t);
    }
  }

  /// After sign-in: ask for permission and save this device's token.
  static Future<void> register() async {
    if (kIsWeb) return WebPush.register();
    if (!_ready) return;
    try {
      await _local
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      final fm = FirebaseMessaging.instance;
      final token = await fm.getToken();
      if (token != null) {
        await _save(token);
        await syncSettings();
      }
      _tokenSub ??= fm.onTokenRefresh.listen(_save);

      if (_handledLaunch) return;
      _handledLaunch = true;
      final initial = await fm.getInitialMessage();
      if (initial != null) return _open(initial.data);
      final launch = await _local.getNotificationAppLaunchDetails();
      final r = launch?.notificationResponse;
      if (launch?.didNotificationLaunchApp == true) _open(_decode(r?.payload), action: r?.actionId);
    } catch (_) {}
  }

  static Future<void> _save(String token) =>
      db.rpc('register_push_token', params: {'t': token, 'l': _isAr ? 'ar' : 'en'});

  /// Tells the server what this phone wants: whether to notify at all, and with
  /// which sound (channel) for whom. Called after sign-in and after every change.
  static Future<void> syncSettings() async {
    if (kIsWeb) return WebPush.syncSettings();
    if (!_ready) return;
    try {
      final token = await FirebaseMessaging.instance.getToken();
      if (token == null) return;
      for (final t in {Settings.tone, ...Settings.people.values, Settings.ring, ...Settings.ringPeople.values}) {
        await ensureChannel(t);
      }
      await db
          .from('push_tokens')
          .update({
            'lang': _isAr ? 'ar' : 'en',
            'messages_on': Settings.messages,
            'calls_on': Settings.calls,
            'channel': Settings.tone.channel,
            'people': {for (final e in Settings.people.entries) e.key: e.value.channel},
          })
          .eq('token', token);
    } catch (_) {}
  }

  /// Before sign-out, so this phone stops getting the account's notifications.
  static Future<void> unregister() async {
    if (kIsWeb) return WebPush.unregister();
    if (!_ready) return;
    try {
      final token = await FirebaseMessaging.instance.getToken();
      if (token != null) await db.from('push_tokens').delete().eq('token', token);
    } catch (_) {}
  }

  /// Asks the server to notify the people concerned. Fire-and-forget.
  static void notify(Map<String, dynamic> body) {
    unawaited(db.functions.invoke('push', body: body).then((_) {}, onError: (_) {}));
  }

  static Future<void> _onForeground(RemoteMessage m) async {
    final d = m.data;
    final n = m.notification;
    if (n == null) return; // calls: the app is open, the call screen shows itself
    final convId = d['conversation_id'] as String?;
    // The chat on screen makes its own small sound, unless its reader is away.
    if (convId != null && convId == openConversation && Peers.instance.active) return;
    final tone = Settings.toneFor(d['sender_id'] as String?);
    await _local.show(
      id: 0,
      title: n.title,
      body: n.body,
      payload: jsonEncode(d),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          tone.channel,
          _channelName(tone),
          importance: Importance.high,
          sound: _sound(tone),
          priority: Priority.high,
          icon: 'ic_notification',
          tag: convId ?? d['type'] as String?,
        ),
      ),
    );
  }

  /// While the phone is in use the call shows as a notification with answer and
  /// decline buttons; with the screen off or locked it opens the ringing screen.
  static Future<void> _showCall(Map<String, dynamic> d) async {
    final video = d['video'] == 'true';
    final inUse = await phoneInUse();
    final body = _isAr
        ? (video ? 'مكالمة فيديو واردة' : 'مكالمة صوتية واردة')
        : (video ? 'Incoming video call' : 'Incoming voice call');
    final ring = Settings.ringFor(d['caller'] as String?);
    await ensureChannel(ring);
    await _local.show(
      id: _callNotificationId,
      title: d['from_name'] as String?,
      body: body,
      payload: jsonEncode({'type': 'call', 'call_id': d['call_id'], 'from': d['caller'], 'to': d['callee']}),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          ring.channel,
          _channelName(ring),
          importance: Importance.max,
          sound: _sound(ring),
          priority: Priority.max,
          category: AndroidNotificationCategory.call,
          fullScreenIntent: !inUse,
          ongoing: true,
          timeoutAfter: 45000,
          icon: 'ic_notification',
          audioAttributesUsage: AudioAttributesUsage.notificationRingtone,
          additionalFlags: Int32List.fromList([_flagInsistent]),
          actions: [
            AndroidNotificationAction(
              'decline',
              _isAr ? 'رفض' : 'Decline',
              titleColor: const Color(0xFFE53935),
              cancelNotification: true,
            ),
            AndroidNotificationAction(
              'accept',
              _isAr ? 'رد' : 'Answer',
              titleColor: const Color(0xFF43A047),
              showsUserInterface: true,
              cancelNotification: true,
            ),
          ],
        ),
      ),
    );
  }

  static Future<void> cancelCall() async {
    try {
      await _local.cancel(id: _callNotificationId);
    } catch (_) {}
  }

  /// Removes a chat's notifications once it is opened. Pushes shown by Android
  /// and by [_onForeground] both use id 0 tagged with the conversation.
  static Future<void> clearConversation(String conversationId) async {
    try {
      await _local.cancel(id: 0, tag: conversationId);
    } catch (_) {}
  }

  static Map<String, dynamic> _decode(String? payload) {
    if (payload == null) return {};
    try {
      return Map<String, dynamic>.from(jsonDecode(payload) as Map);
    } catch (_) {
      return {};
    }
  }

  /// Opens what a notification is about, for notifications shown outside Firebase.
  static void openChat(Map<String, dynamic> d) => _open(d);

  static void _open(Map<String, dynamic> d, {String? action}) {
    final nav = _navigatorKey.currentState;
    if (nav == null) return;
    switch (d['type']) {
      case 'call':
        // The ringing screen comes with the caller's next offer; "Answer" picks it up right away.
        final callId = d['call_id'] as String?;
        if (action == 'accept' && callId != null) CallService.instance.answerWhenReady(callId);
      case 'message':
        final convId = d['conversation_id'] as String?;
        if (convId == null || convId == openConversation) return;
        nav.push(
          MaterialPageRoute(
            builder: (_) => ChatPage(
              conversationId: convId,
              isGroup: d['is_group'] == 'true',
              title: d['chat_title'] as String? ?? '',
            ),
          ),
        );
      case 'friend_request':
        nav.push(MaterialPageRoute(builder: (_) => const FriendsPage(initialTab: 1)));
      case 'friend_accept':
        nav.push(MaterialPageRoute(builder: (_) => const FriendsPage()));
      case 'report':
        final id = d['report_id'] as String?;
        if (id != null) nav.push(MaterialPageRoute(builder: (_) => ReportPage(reportId: id)));
    }
  }
}
