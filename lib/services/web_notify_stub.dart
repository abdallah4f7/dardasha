// Phones get their notifications through Firebase (push.dart).
bool get supported => false;

String get permission => 'denied';

Future<void> ask() async {}

void show({required String title, required String body, required String tag, required void Function() onTap}) {}
