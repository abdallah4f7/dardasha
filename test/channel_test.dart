import 'package:chat/services/api.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  SendRules rules({required bool ownersOnly, bool? ownerSends, bool? memberSends}) => (
    ownersOnly: ownersOnly,
    mainOwner: 'main',
    members: {
      'main': (owner: true, canSend: false),
      'owner': (owner: true, canSend: ownerSends),
      'member': (owner: false, canSend: memberSends),
    },
  );

  test('a normal group: everyone sends, unless an owner stopped them', () {
    final r = rules(ownersOnly: false);
    expect(['main', 'owner', 'member'].every(r.sends), isTrue);
    expect(rules(ownersOnly: false, memberSends: false).sends('member'), isFalse);
    expect(rules(ownersOnly: false, ownerSends: false).sends('owner'), isFalse);
    expect(r.sends('stranger'), isFalse);
  });

  test('a channel: only owners send, and whoever they let', () {
    final r = rules(ownersOnly: true);
    expect(r.sends('main'), isTrue); // the main owner always does
    expect(r.sends('owner'), isTrue);
    expect(r.sends('member'), isFalse);
    expect(rules(ownersOnly: true, memberSends: true).sends('member'), isTrue);
    expect(rules(ownersOnly: true, ownerSends: false).sends('owner'), isFalse);
    // What each would do with nothing set for them.
    expect(r.usual('member'), isFalse);
    expect(r.usual('owner'), isTrue);
  });
}
