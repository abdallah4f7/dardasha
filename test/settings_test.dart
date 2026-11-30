import 'package:chat/pages/settings_page.dart';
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
    Settings.people = {'u1': const Tone.phone('content://x/2', 'Beep')};
    await Settings.saveNotifications();
    await Settings.setTheme(ThemeMode.dark);
    await Settings.setLanguage('en');

    Settings.people = {};
    await Settings.load();
    expect(Settings.messages, isFalse);
    expect(Settings.tone, const Tone('pop'));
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
    expect(find.text('الوضع الليلي'), findsOneWidget);
    await tester.tap(find.text('داكن'));
    await tester.pumpAndSettle();
    expect(Settings.theme.value, ThemeMode.dark);
    expect(find.text('حذف الحساب'), findsOneWidget);
  });
}
