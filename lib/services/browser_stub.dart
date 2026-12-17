// Phones' apps get their notifications through Firebase (push.dart).
bool get supported => false;

String get permission => 'denied';

Future<String> ask() async => 'denied';

bool get focused => true;

void show({required String title, required String body, required String tag, Map<String, dynamic> data = const {}}) {}

void showCall({
  required String callId,
  required String title,
  required String body,
  required String answer,
  required String decline,
  required bool notify,
}) {}

void hideCall(String callId) {}

void onAction(void Function(String action, String callId, Map<String, dynamic> data) fn) {}

Future<String?> pushToken(Map<String, String> config) async => null;

Future<void> pushOff() async {}

String? takeLaunch() => null;
