import 'package:flutter_webrtc/flutter_webrtc.dart';

// Phones change the microphone's own sound instead (VoiceFx.kt).

bool get available => false;

void set(String voice) {}

MediaStream start(MediaStream mic) => mic;

void stop() {}
