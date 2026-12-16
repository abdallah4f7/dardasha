import 'package:chat/models.dart';
import 'package:chat/widgets/message_bubble.dart';
import 'package:chat/widgets/poll.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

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
  PollContent.me = () => 'me';

  testWidgets('a poll shows its answers, counts and who voted', (t) async {
    final poll = Message(
      id: 'p',
      conversationId: 'c',
      senderId: 'them',
      type: 'poll',
      content: 'وين نتعشى؟',
      meta: {
        'options': ['برجر', 'شاورما', 'كبسة'],
        'multi': false,
      },
      createdAt: DateTime.now(),
    );
    await t.pumpWidget(
      app(
        Scaffold(
          body: ListView(
            children: [
              MessageBubble(
                message: poll,
                mine: false,
                onReply: (_) {},
                onReact: (_) {},
                onEdit: (_) {},
                onDelete: (_) {},
                votes: const [(userId: 'me', option: 1), (userId: 'a', option: 1), (userId: 'b', option: 2)],
              ),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('وين نتعشى؟'), findsOneWidget);
    expect(find.text('اختر جواب واحد'), findsOneWidget);
    expect(find.text('الأصوات: 3'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // شاورما
    expect(find.byIcon(Icons.radio_button_checked_rounded), findsOneWidget); // my answer
    await t.tap(find.text('الأصوات: 3'));
    await t.pumpAndSettle();
    expect(find.text('أنت'), findsOneWidget);
  });

  testWidgets('a new poll needs a question and two answers', (t) async {
    NewPoll? made;
    await t.pumpWidget(
      app(
        Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () async =>
                  made = await Navigator.of(c).push<NewPoll>(MaterialPageRoute(builder: (_) => const NewPollPage())),
              child: const Text('go'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('go'));
    await t.pumpAndSettle();
    final send = find.widgetWithText(TextButton, 'إرسال');
    expect(t.widget<TextButton>(send).onPressed, isNull);
    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), 'وش نلعب؟');
    await t.enterText(fields.at(1), 'فورتنايت');
    await t.pump();
    expect(t.widget<TextButton>(send).onPressed, isNull); // one answer isn't a poll
    await t.enterText(fields.at(2), 'ماينكرافت');
    await t.tap(find.text('إضافة خيار'));
    await t.pump();
    expect(find.byType(TextField), findsNWidgets(4));
    await t.tap(find.text('يقدر يختار أكثر من جواب'));
    await t.pump();
    await t.tap(send);
    await t.pumpAndSettle();
    expect(made?.question, 'وش نلعب؟');
    expect(made?.options, ['فورتنايت', 'ماينكرافت']); // the empty one is left out
    expect(made?.multi, isTrue);
  });
}
