// Phones ring through Firebase and the call screen (push.dart).
void show({
  required String callId,
  required String title,
  required String body,
  required String answer,
  required String decline,
}) {}

void hide(String callId) {}

void onAction(void Function(String action, String callId) fn) {}
