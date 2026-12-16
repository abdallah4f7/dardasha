import 'package:chat/pages/settings_page.dart';
import 'package:chat/services/presence.dart';
import 'package:chat/services/settings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('each sound has its own channel, and the first keeps the old one', () {
    expect(Tone.dardasha.channel, 'messages_v2');
    expect(const Tone('bell').channel, 'msg_bell');
    final a = const Tone.phone('content://media/internal/audio/media/12', 'Ding').channel;
    final b = const Tone.phone('content://media/internal/audio/media/13', 'Ding').channel;
    expect(a, startsWith('msg_phone_'));
    expect(a, isNot(b));
    expect(Tone.builtIn.map((t) => t.channel).toSet(), hasLength(5));
  });

  test('ringtones have their own channels, apart from message sounds', () {
    expect(Ring.dardasha.channel, 'calls_v2');
    expect(Ring.dardasha.raw, 'dardasha_ring');
    expect(const Ring('knock').channel, 'call_knock');
    expect(const Ring.phone('content://x/1', 'Old').channel, startsWith('call_phone_'));
    expect(Ring.dardasha, isNot(Tone.dardasha));
    expect({...Tone.builtIn, ...Ring.builtIn}, hasLength(13));
    for (final r in [...Ring.builtIn, const Ring.phone('content://x/1', 'Mine')]) {
      expect(Ring.fromMap(r.toMap()), r);
    }
  });

  test('ticks: sent, then on their phone, then read by everyone', () {
    final at = DateTime.utc(2026, 11, 30, 12);
    final before = at.subtract(const Duration(minutes: 1));
    final after = at.add(const Duration(minutes: 1));
    expect(Peers.receipt(at, []), Receipt.sent);
    expect(Peers.receipt(at, [(delivered: before, read: before)]), Receipt.sent);
    expect(Peers.receipt(at, [(delivered: after, read: before)]), Receipt.delivered);
    expect(Peers.receipt(at, [(delivered: after, read: after)]), Receipt.read);
    expect(Peers.receipt(at, [(delivered: at, read: at)]), Receipt.read);
    // A group: read only once all have read it.
    expect(Peers.receipt(at, [(delivered: after, read: after), (delivered: after, read: null)]), Receipt.delivered);
    expect(Peers.receipt(at, [(delivered: after, read: after), (delivered: null, read: null)]), Receipt.sent);
    // Hiding my own read ticks hides everyone's from me too.
    Peers.hideRead = true;
    expect(Peers.receipt(at, [(delivered: after, read: after)]), Receipt.delivered);
    Peers.hideRead = false;
  });

  test('a sound survives being saved', () {
    for (final t in [...Tone.builtIn, const Tone.phone('content://x/1', 'Mine')]) {
      expect(Tone.fromMap(t.toMap()), t);
    }
    expect(Tone.fromMap({'id': 'gone'}), Tone.dardasha);
  });

  test('settings are kept between starts', () async {
    SharedPreferences.setMockInitialValues({});
    await Settings.load();
    expect(Settings.messages, isTrue);
    expect(Settings.toneFor('someone'), Tone.dardasha);
    Settings.messages = false;
    Settings.tone = const Tone('pop');
    Settings.ring = const Ring('digital');
    Settings.ringPeople = {'u1': const Ring('knock')};
    Settings.people = {'u1': const Tone.phone('content://x/2', 'Beep')};
    await Settings.saveNotifications();
    await Settings.setTheme(ThemeMode.dark);
    await Settings.setLanguage('en');

    Settings.people = {};
    Settings.ringPeople = {};
    await Settings.load();
    expect(Settings.messages, isFalse);
    expect(Settings.tone, const Tone('pop'));
    expect(Settings.ring, const Ring('digital'));
    expect(Settings.ringFor('u1'), const Ring('knock'));
    expect(Settings.ringFor('u2'), const Ring('digital'));
    expect(Settings.ringFor(null), const Ring('digital'));
    expect(Settings.toneFor('u1').title, 'Beep');
    expect(Settings.toneFor('u2'), const Tone('pop'));
    expect(Settings.theme.value, ThemeMode.dark);
    expect(Settings.language.value, 'en');
  });

  testWidgets('the settings page fits a narrow phone in Arabic', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await Settings.load();
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ar'),
        supportedLocales: [Locale('ar'), Locale('en')],
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    // Top to bottom, as the page is laid out.
    expect(find.text('نغمة الاتصال'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('خلّ أصدقائي يعرفون وش ألعب'), 200);
    expect(find.text('خلّ أصدقائي يعرفون وش ألعب'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('علامات القراءة'), 200);
    expect(find.text('علامات القراءة'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('داكن'), 200);
    expect(find.text('الوضع الليلي'), findsOneWidget);
    await tester.tap(find.text('داكن'));
    await tester.pumpAndSettle();
    expect(Settings.theme.value, ThemeMode.dark);
    await tester.scrollUntilVisible(find.text('حذف الحساب'), 200);
    expect(find.text('حذف الحساب'), findsOneWidget);
  });

  testWidgets('the ringtone list keeps Save in sight on a small phone', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await Settings.load();
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('ar'),
        supportedLocales: [Locale('ar'), Locale('en')],
        localizationsDelegates: [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: SettingsPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('نغمة الاتصال'));
    await tester.pumpAndSettle();
    final save = find.widgetWithText(FilledButton, 'حفظ');
    expect(save.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
