import 'dart:typed_data';

import 'package:chat/models.dart';
import 'package:chat/widgets/media_send.dart';
import 'package:chat/widgets/message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

Widget app(Widget home) => MaterialApp(
  locale: const Locale('ar'),
  supportedLocales: const [Locale('ar'), Locale('en')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  home: home,
);

void main() {
  final msg = Message(
    id: 'm',
    conversationId: 'c',
    senderId: 'them',
    type: 'text',
    content: 'هلا',
    meta: const {},
    createdAt: DateTime.now(),
  );

  Future<List<String>> pump(WidgetTester t, {required bool selecting}) async {
    final taps = <String>[];
    await t.pumpWidget(
      app(
        Scaffold(
          body: ListView(
            children: [
              MessageBubble(
                message: msg,
                mine: false,
                onReply: (_) {},
                onReact: (_) {},
                onEdit: (_) {},
                onDelete: (_) {},
                onSelect: () => taps.add('select'),
                selecting: selecting,
              ),
            ],
          ),
        ),
      ),
    );
    return taps;
  }

  testWidgets('a tap beside a message selects it, a tap on it does not', (t) async {
    final taps = await pump(t, selecting: false);
    await t.tap(find.text('هلا'));
    await t.pump(const Duration(milliseconds: 500));
    expect(taps, isEmpty);
    // The bubble sits on the right in Arabic; the far left of its row is empty.
    final row = t.getRect(find.byType(MessageBubble));
    await t.tapAt(Offset(row.left + 10, row.center.dy));
    await t.pump(const Duration(milliseconds: 500));
    expect(taps, ['select']);
  });

  testWidgets('while selecting, a tap on the message toggles it', (t) async {
    final taps = await pump(t, selecting: true);
    await t.tap(find.text('هلا'));
    await t.pump(const Duration(milliseconds: 500));
    expect(taps, ['select']);
  });

  testWidgets('picked photos wait for send, with words', (t) async {
    MediaToSend? sent;
    final files = [
      for (final n in ['a.jpg', 'b.mp4', 'c.jpg']) XFile.fromData(Uint8List(0), name: n, path: n),
    ];
    await t.pumpWidget(
      app(
        Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () async => sent = await Navigator.of(c).push<MediaToSend>(
                MaterialPageRoute(
                  builder: (_) => MediaSendPage(files: files, picker: ImagePicker()),
                ),
              ),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    expect(find.text('الصور والفيديو · 3'), findsOneWidget);
    await t.tap(find.byIcon(Icons.close).first);
    await t.pump();
    expect(find.text('الصور والفيديو · 2'), findsOneWidget);
    expect(sent, isNull); // nothing went by itself
    await t.enterText(find.byType(TextField), 'صور الطلعة');
    await t.tap(find.byIcon(Icons.send_rounded));
    await t.pumpAndSettle();
    expect(sent?.files.map((f) => f.name), ['b.mp4', 'c.jpg']);
    expect(sent?.caption, 'صور الطلعة');
    expect(isVideoFile(sent!.files.first), isTrue);
  });
}
