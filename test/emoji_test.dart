import 'package:chat/emoji_list.dart';
import 'package:chat/services/emojis.dart';
import 'package:chat/widgets/emoji_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const path = '0b7e8f1a-1111-4222-8333-944455556666/7c2d3e4f-aaaa-4bbb-8ccc-ddddeeeeffff.png';

  test('the list leaves out what it should', () {
    final all = emojiCategories.expand((c) => c.emojis).toSet();
    const banned = [
      '🇮🇱', '🏳️‍🌈', '🏳️‍⚧️', // flags
      '👩', '👧', '👵', '💃', '👸', '🤰', '🧕', '👯', // women
      '🍺', '🍻', '🍷', '🍸', '🍹', '🥃', '🍾', '🥂', '🍶', // alcohol
      '🐷', '🐖', '🐽', '🥓', '🎰', '🚬', // pork, gambling, smoking
      '🎵', '🎶', '🎸', '🎹', '🎺', '🎷', '🥁', '🎻', '🎤', '🎧', // music
      '✝️', '☦️', '✡️', '🕎', '☸️', '🕉️', '☯️', '⛪', '🛕', '🕍', '🔮', '🗿', // other religions, fortune telling, idols
    ];
    for (final e in banned) {
      expect(all.contains(e), isFalse, reason: e);
    }
    expect(all, containsAll(['😂', '❤️', '👍', '🕋', '🇸🇦', '🇵🇸', '☪️', '🎲', '♟️', '🃏']));
  });

  test('a home-made emoji is one letter while typing and a token when sent', () {
    final c = EmojiTextController();
    c.insert(text: 'hi ');
    c.insert(path: path);
    expect(c.text.length, 4);
    c.insert(text: '!');
    expect(c.encoded, 'hi ⟦e:$path⟧!');

    final again = EmojiTextController()..encoded = 'yo ⟦e:$path⟧';
    expect(again.text.length, 4);
    expect(again.encoded, 'yo ⟦e:$path⟧');
  });

  test('previews show a picture sign instead of the token', () {
    expect(CustomEmojis.plain('hi ⟦e:$path⟧'), 'hi 🖼️');
    expect(CustomEmojis.plain('⟦e:../etc/passwd⟧'), '⟦e:../etc/passwd⟧');
  });

  testWidgets('the panel fits a narrow phone in Arabic and types what is tapped', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final typed = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar'), Locale('en')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: 280,
              child: EmojiPanel(onEmoji: typed.add, onCustom: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('😂').first);
    expect(typed, ['😂']);
    await tester.tap(find.text('حقي'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.add), findsOneWidget);
  });
}
